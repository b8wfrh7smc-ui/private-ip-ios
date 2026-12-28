package hub

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"time"

	_ "modernc.org/sqlite"
)

// The schema is the full list of what we keep. There is no place for IP addresses, sites or connection times.
const schema = `
CREATE TABLE IF NOT EXISTS customers (
	id TEXT PRIMARY KEY,             -- Apple's original purchase number
	product TEXT NOT NULL,
	trial INTEGER NOT NULL,
	expires_at INTEGER NOT NULL,
	revoked INTEGER NOT NULL,
	signed_at INTEGER NOT NULL       -- when Apple signed this state, in ms; older messages are ignored
);
CREATE TABLE IF NOT EXISTS devices (
	id TEXT PRIMARY KEY,
	customer_id TEXT NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
	name TEXT NOT NULL,
	public_key TEXT NOT NULL UNIQUE,
	token_hash TEXT NOT NULL UNIQUE,
	ip INTEGER NOT NULL UNIQUE,      -- address inside the tunnel
	added_day TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS devices_customer ON devices(customer_id);
CREATE TABLE IF NOT EXISTS messages (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	customer_id TEXT NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
	from_admin INTEGER NOT NULL,
	text TEXT NOT NULL,
	created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS messages_customer ON messages(customer_id, id);
CREATE TABLE IF NOT EXISTS nodes (
	id TEXT PRIMARY KEY,
	city TEXT NOT NULL,
	host TEXT NOT NULL,
	port INTEGER NOT NULL,
	token_hash TEXT NOT NULL UNIQUE,
	public_key TEXT NOT NULL DEFAULT '',
	enabled INTEGER NOT NULL DEFAULT 1,
	load REAL NOT NULL DEFAULT 0,
	active INTEGER NOT NULL DEFAULT 0,
	mbps REAL NOT NULL DEFAULT 0,
	seen_at INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS audit (id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, action TEXT NOT NULL);
`

const (
	maxDevices = 5
	// Apple can take a while to confirm a renewal. Nobody loses the VPN because of that.
	grace     = 24 * time.Hour
	retention = 90 * 24 * time.Hour
	firstIP   = 2     // 10.66.0.1 is the server
	lastIP    = 65534 // 10.66.255.254
)

var (
	errNotFound     = errors.New("not found")
	errTooMany      = errors.New("device limit reached")
	errKeyInUse     = errors.New("key belongs to another customer")
	errNoPlan       = errors.New("no active plan")
	errAddressSpace = errors.New("no free addresses")
)

type customer struct {
	ID, Product    string
	Trial, Revoked bool
	Expires        time.Time
	SignedAt       int64
}

func (c customer) Active(now time.Time) bool { return !c.Revoked && now.Before(c.Expires.Add(grace)) }

type device struct {
	ID, CustomerID, Name, PublicKey, AddedDay string
	IP                                        int
}

func (d device) IPv4() string { return fmt.Sprintf("10.66.%d.%d", d.IP>>8, d.IP&255) }
func (d device) IPv6() string { return fmt.Sprintf("fd66::%x", d.IP) }

type message struct {
	ID        int64
	FromAdmin bool
	Text      string
	At        time.Time
}

type node struct {
	ID, City, Host, PublicKey string
	Port, Active              int
	Enabled                   bool
	Load, Mbps                float64
	Seen                      time.Time
}

func (n node) Online(now time.Time) bool {
	return n.PublicKey != "" && now.Sub(n.Seen) < 45*time.Second
}

type store struct{ db *sql.DB }

func openStore(path string) (*store, error) {
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=foreign_keys(1)&_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)&_pragma=secure_delete(1)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1) // one writer, no lock errors
	if _, err := db.Exec(schema); err != nil {
		db.Close()
		return nil, err
	}
	return &store{db}, nil
}

func randomToken() string {
	b := make([]byte, 32)
	rand.Read(b)
	return base64.RawURLEncoding.EncodeToString(b)
}

func hashToken(t string) string {
	h := sha256.Sum256([]byte(t))
	return hex.EncodeToString(h[:])
}

func (s *store) exec(q string, args ...any) error {
	r, err := s.db.Exec(q, args...)
	if err != nil {
		return err
	}
	if n, _ := r.RowsAffected(); n == 0 {
		return errNotFound
	}
	return nil
}

// ---- customers ----

const customerCols = `id, product, trial, expires_at, revoked, signed_at`

func scanCustomer(r interface{ Scan(...any) error }) (c customer, err error) {
	var exp int64
	err = r.Scan(&c.ID, &c.Product, &c.Trial, &exp, &c.Revoked, &c.SignedAt)
	c.Expires = time.Unix(exp, 0)
	if errors.Is(err, sql.ErrNoRows) {
		err = errNotFound
	}
	return
}

// saveCustomer keeps whichever state Apple signed last and returns it.
func (s *store) saveCustomer(c customer) (customer, error) {
	_, err := s.db.Exec(`INSERT INTO customers (`+customerCols+`) VALUES (?,?,?,?,?,?)
		ON CONFLICT(id) DO UPDATE SET product=excluded.product, trial=excluded.trial, expires_at=excluded.expires_at,
			revoked=excluded.revoked, signed_at=excluded.signed_at WHERE excluded.signed_at > customers.signed_at`,
		c.ID, c.Product, c.Trial, c.Expires.Unix(), c.Revoked, c.SignedAt)
	if err != nil {
		return customer{}, err
	}
	return s.customer(c.ID)
}

func (s *store) customer(id string) (customer, error) {
	return scanCustomer(s.db.QueryRow(`SELECT `+customerCols+` FROM customers WHERE id=?`, id))
}

func (s *store) customers(limit int) (out []customer, err error) {
	rows, err := s.db.Query(`SELECT `+customerCols+` FROM customers ORDER BY expires_at DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		c, err := scanCustomer(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

func (s *store) deleteCustomer(id string) error {
	return s.exec(`DELETE FROM customers WHERE id=?`, id)
}

// ---- devices ----

const deviceCols = `id, customer_id, name, public_key, ip, added_day`

func scanDevice(r interface{ Scan(...any) error }) (d device, err error) {
	err = r.Scan(&d.ID, &d.CustomerID, &d.Name, &d.PublicKey, &d.IP, &d.AddedDay)
	if errors.Is(err, sql.ErrNoRows) {
		err = errNotFound
	}
	return
}

// addDevice registers a key, or gives a new token to a device that is already registered.
func (s *store) addDevice(customerID, name, key string, now time.Time) (d device, token string, err error) {
	tx, err := s.db.Begin()
	if err != nil {
		return d, "", err
	}
	defer tx.Rollback()
	token = randomToken()
	d, err = scanDevice(tx.QueryRow(`SELECT `+deviceCols+` FROM devices WHERE public_key=?`, key))
	switch {
	case err == nil && d.CustomerID != customerID:
		return device{}, "", errKeyInUse
	case err == nil:
		if _, err = tx.Exec(`UPDATE devices SET token_hash=? WHERE id=?`, hashToken(token), d.ID); err != nil {
			return device{}, "", err
		}
		return d, token, tx.Commit()
	case !errors.Is(err, errNotFound):
		return device{}, "", err
	}
	var n int
	if err = tx.QueryRow(`SELECT COUNT(*) FROM devices WHERE customer_id=?`, customerID).Scan(&n); err != nil {
		return device{}, "", err
	}
	if n >= maxDevices {
		return device{}, "", errTooMany
	}
	// Lowest free address.
	var ip int
	if err = tx.QueryRow(`SELECT MIN(c) FROM (SELECT ? AS c UNION ALL SELECT ip+1 FROM devices)
		WHERE c NOT IN (SELECT ip FROM devices)`, firstIP).Scan(&ip); err != nil {
		return device{}, "", err
	}
	if ip > lastIP {
		return device{}, "", errAddressSpace
	}
	d = device{ID: randomToken()[:16], CustomerID: customerID, Name: name, PublicKey: key, IP: ip, AddedDay: now.UTC().Format("2006-01-02")}
	if _, err = tx.Exec(`INSERT INTO devices (id, customer_id, name, public_key, token_hash, ip, added_day) VALUES (?,?,?,?,?,?,?)`,
		d.ID, d.CustomerID, d.Name, d.PublicKey, hashToken(token), d.IP, d.AddedDay); err != nil {
		return device{}, "", err
	}
	return d, token, tx.Commit()
}

func (s *store) deviceByToken(token string) (device, error) {
	return scanDevice(s.db.QueryRow(`SELECT `+deviceCols+` FROM devices WHERE token_hash=?`, hashToken(token)))
}

func (s *store) queryDevices(where string, args ...any) (out []device, err error) {
	rows, err := s.db.Query(`SELECT devices.id, customer_id, name, public_key, ip, added_day FROM devices `+where, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		d, err := scanDevice(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

func (s *store) devices(customerID string) ([]device, error) {
	return s.queryDevices(`WHERE customer_id=? ORDER BY added_day, ip`, customerID)
}

// activeDevices are the ones the VPN servers let in.
func (s *store) activeDevices(now time.Time) ([]device, error) {
	return s.queryDevices(`JOIN customers c ON c.id=customer_id WHERE c.revoked=0 AND c.expires_at>? ORDER BY ip`, now.Add(-grace).Unix())
}

func (s *store) deleteDevice(customerID, id string) error {
	return s.exec(`DELETE FROM devices WHERE customer_id=? AND id=?`, customerID, id)
}

// ---- support ----

func (s *store) addMessage(customerID, text string, fromAdmin bool, now time.Time) error {
	return s.exec(`INSERT INTO messages (customer_id, from_admin, text, created_at) VALUES (?,?,?,?)`, customerID, fromAdmin, text, now.Unix())
}

func (s *store) messages(customerID string) (out []message, err error) {
	rows, err := s.db.Query(`SELECT id, from_admin, text, created_at FROM messages WHERE customer_id=? ORDER BY id`, customerID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var m message
		var at int64
		if err := rows.Scan(&m.ID, &m.FromAdmin, &m.Text, &at); err != nil {
			return nil, err
		}
		m.At = time.Unix(at, 0)
		out = append(out, m)
	}
	return out, rows.Err()
}

func (s *store) recentMessageCount(customerID string, since time.Time) (n int, err error) {
	err = s.db.QueryRow(`SELECT COUNT(*) FROM messages WHERE customer_id=? AND from_admin=0 AND created_at>?`, customerID, since.Unix()).Scan(&n)
	return
}

type thread struct {
	CustomerID, Last string
	Waiting          bool
	Since            time.Time // first message still waiting for an answer, or the last message
}

func (t thread) Late(now time.Time) bool { return t.Waiting && now.Sub(t.Since) > 12*time.Hour }

// threads lists conversations, the longest waiting first.
func (s *store) threads() (out []thread, err error) {
	rows, err := s.db.Query(`
		SELECT m.customer_id, m.text, m.from_admin=0,
			COALESCE((SELECT MIN(w.created_at) FROM messages w WHERE w.customer_id=m.customer_id AND w.from_admin=0
				AND w.id > COALESCE((SELECT MAX(a.id) FROM messages a WHERE a.customer_id=m.customer_id AND a.from_admin=1), 0)), m.created_at)
		FROM messages m WHERE m.id IN (SELECT MAX(id) FROM messages GROUP BY customer_id)
		ORDER BY m.from_admin, CASE WHEN m.from_admin=0 THEN 4 ELSE 0 END, 4 ASC LIMIT 500`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var t thread
		var at int64
		if err := rows.Scan(&t.CustomerID, &t.Last, &t.Waiting, &at); err != nil {
			return nil, err
		}
		t.Since = time.Unix(at, 0)
		out = append(out, t)
	}
	return out, rows.Err()
}

// ---- nodes ----

const nodeCols = `id, city, host, port, public_key, enabled, load, active, mbps, seen_at`

func scanNode(r interface{ Scan(...any) error }) (n node, err error) {
	var seen int64
	err = r.Scan(&n.ID, &n.City, &n.Host, &n.Port, &n.PublicKey, &n.Enabled, &n.Load, &n.Active, &n.Mbps, &seen)
	n.Seen = time.Unix(seen, 0)
	if errors.Is(err, sql.ErrNoRows) {
		err = errNotFound
	}
	return
}

func (s *store) nodes() (out []node, err error) {
	rows, err := s.db.Query(`SELECT ` + nodeCols + ` FROM nodes ORDER BY rowid`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		n, err := scanNode(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, n)
	}
	return out, rows.Err()
}

func (s *store) addNode(city, host string, port int) (id, token string, err error) {
	id, token = randomToken()[:12], randomToken()
	return id, token, s.exec(`INSERT INTO nodes (id, city, host, port, token_hash) VALUES (?,?,?,?,?)`, id, city, host, port, hashToken(token))
}

func (s *store) newNodeToken(id string) (string, error) {
	t := randomToken()
	return t, s.exec(`UPDATE nodes SET token_hash=? WHERE id=?`, hashToken(t), id)
}

func (s *store) nodeByToken(token string) (node, error) {
	return scanNode(s.db.QueryRow(`SELECT `+nodeCols+` FROM nodes WHERE token_hash=?`, hashToken(token)))
}

func (s *store) reportNode(id, key string, load, mbps float64, active int, now time.Time) error {
	return s.exec(`UPDATE nodes SET public_key=?, load=?, mbps=?, active=?, seen_at=? WHERE id=?`, key, load, mbps, active, now.Unix(), id)
}

func (s *store) enableNode(id string, on bool) error {
	return s.exec(`UPDATE nodes SET enabled=? WHERE id=?`, on, id)
}
func (s *store) deleteNode(id string) error { return s.exec(`DELETE FROM nodes WHERE id=?`, id) }

// ---- everything else ----

type counts struct{ Active, Trial, Yearly, Monthly, Devices int }

func (s *store) counts(now time.Time) (c counts, err error) {
	err = s.db.QueryRow(`SELECT COUNT(*), COALESCE(SUM(trial),0), COALESCE(SUM(product LIKE '%yearly'),0), COALESCE(SUM(product LIKE '%monthly'),0)
		FROM customers WHERE revoked=0 AND expires_at>?`, now.Unix()).Scan(&c.Active, &c.Trial, &c.Yearly, &c.Monthly)
	if err == nil {
		err = s.db.QueryRow(`SELECT COUNT(*) FROM devices`).Scan(&c.Devices)
	}
	return
}

func (s *store) setting(key string) string {
	var v string
	s.db.QueryRow(`SELECT value FROM settings WHERE key=?`, key).Scan(&v)
	return v
}

func (s *store) setSetting(key, value string) error {
	return s.exec(`INSERT INTO settings VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value`, key, value)
}

type auditEntry struct {
	At     time.Time
	Action string
}

func (s *store) log(action string, now time.Time) {
	s.db.Exec(`INSERT INTO audit (at, action) VALUES (?,?)`, now.Unix(), action)
}

func (s *store) auditLog() (out []auditEntry, err error) {
	rows, err := s.db.Query(`SELECT at, action FROM audit ORDER BY id DESC LIMIT 200`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var a auditEntry
		var at int64
		if err := rows.Scan(&at, &a.Action); err != nil {
			return nil, err
		}
		a.At = time.Unix(at, 0)
		out = append(out, a)
	}
	return out, rows.Err()
}

// cleanUp removes what we no longer need: old messages, and customers whose plan ended 90 days ago.
func (s *store) cleanUp(now time.Time) error {
	cut := now.Add(-retention).Unix()
	for _, q := range []string{`DELETE FROM messages WHERE created_at<?`, `DELETE FROM customers WHERE expires_at<?`, `DELETE FROM audit WHERE at<?`} {
		if _, err := s.db.Exec(q, cut); err != nil {
			return err
		}
	}
	return nil
}
