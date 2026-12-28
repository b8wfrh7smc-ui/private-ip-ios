package hub

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/subtle"
	"embed"
	"encoding/base32"
	"encoding/binary"
	"errors"
	"fmt"
	"html/template"
	"log"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"golang.org/x/crypto/bcrypt"
)

//go:embed web/*.html web/admin.css
var web embed.FS

const (
	sessionLife = 12 * time.Hour
	cookieName  = "__Host-admin"
)

type session struct {
	csrf    string
	expires time.Time
}

type admin struct {
	h        *Hub
	pages    map[string]*template.Template
	mu       sync.Mutex
	sessions map[string]session // by hashed token; signing out everywhere is a restart
	lastStep int64              // a 2FA code works once
}

func newAdmin(h *Hub) *admin {
	a := &admin{h: h, pages: map[string]*template.Template{}, sessions: map[string]session{}}
	funcs := template.FuncMap{
		"dict":    func(n node, now time.Time) map[string]any { return map[string]any{"Node": n, "Now": now} },
		"percent": func(f float64) int { return int(f*100 + .5) },
		"day":     func(t time.Time) string { return t.UTC().Format("2 Jan 2006") },
		"when":    func(t time.Time) string { return t.UTC().Format("2 Jan 15:04") + " UTC" },
		"plan": func(p string) string {
			_, name, _ := strings.Cut(p, ".")
			return strings.ToUpper(name[:min(1, len(name))]) + name[min(1, len(name)):]
		},
		"ago": func(t time.Time) string {
			d := h.now().Sub(t)
			switch {
			case d < time.Minute:
				return "just now"
			case d < time.Hour:
				return fmt.Sprintf("%d min ago", int(d.Minutes()))
			case d < 48*time.Hour:
				return fmt.Sprintf("%d h ago", int(d.Hours()))
			}
			return fmt.Sprintf("%d days ago", int(d.Hours()/24))
		},
	}
	for _, p := range []string{"login", "overview", "servers", "server_added", "customers", "customer", "support", "audit"} {
		a.pages[p] = template.Must(template.New("layout.html").Funcs(funcs).ParseFS(web, "web/layout.html", "web/"+p+".html"))
	}
	return a
}

func (a *admin) routes(m *http.ServeMux) {
	m.HandleFunc("GET /admin/login", a.loginPage)
	m.HandleFunc("POST /admin/login", a.login)
	m.HandleFunc("GET /admin/admin.css", func(w http.ResponseWriter, r *http.Request) { http.ServeFileFS(w, r, web, "web/admin.css") })
	get := func(path string, f adminHandler) { m.HandleFunc("GET "+path, a.guard(f)) }
	post := func(path string, f adminHandler) { m.HandleFunc("POST "+path, a.guard(f)) }
	get("/admin", a.overview)
	get("/admin/servers", a.servers)
	get("/admin/customers", a.customers)
	get("/admin/customers/{id}", a.customer)
	get("/admin/support", a.support)
	get("/admin/audit", a.audit)
	post("/admin/logout", a.logout)
	post("/admin/servers", a.addServer)
	post("/admin/servers/{id}/{action}", a.changeServer)
	post("/admin/customers/{id}/reply", a.replyToCustomer)
	post("/admin/customers/{id}/delete", a.deleteCustomer)
	post("/admin/customers/{id}/devices/{device}/delete", a.deleteDevice)
}

type adminHandler func(http.ResponseWriter, *http.Request, session)

func (a *admin) headers(w http.ResponseWriter) {
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Robots-Tag", "noindex")
}

func (a *admin) render(w http.ResponseWriter, code int, page string, s session, data map[string]any) {
	a.headers(w)
	if data == nil {
		data = map[string]any{}
	}
	data["Page"], data["CSRF"], data["Now"] = page, s.csrf, a.h.now()
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(code)
	if err := a.pages[page].Execute(w, data); err != nil {
		log.Printf("page %s: %v", page, err)
	}
}

// ---- signing in ----

// SetAdmin stores a new password and returns the 2FA secret for an authenticator app.
func (h *Hub) SetAdmin(password string) (secret string, err error) {
	if len(password) < 12 || len(password) > 72 {
		return "", errors.New("use a password of 12 to 72 characters")
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), 12)
	if err != nil {
		return "", err
	}
	raw := make([]byte, 20)
	rand.Read(raw)
	secret = base32.StdEncoding.EncodeToString(raw)
	if err = h.store.setSetting("admin_password", string(hash)); err == nil {
		err = h.store.setSetting("admin_totp", secret)
	}
	return
}

func totp(secret string, step int64) string {
	key, err := base32.StdEncoding.DecodeString(secret)
	if err != nil || len(key) == 0 {
		return ""
	}
	mac := hmac.New(sha1.New, key)
	binary.Write(mac, binary.BigEndian, step)
	sum := mac.Sum(nil)
	at := sum[len(sum)-1] & 15
	return fmt.Sprintf("%06d", (binary.BigEndian.Uint32(sum[at:])&0x7fffffff)%1_000_000)
}

func (a *admin) checkLogin(password, code string) bool {
	hash, secret := a.h.store.setting("admin_password"), a.h.store.setting("admin_totp")
	okPassword := bcrypt.CompareHashAndPassword([]byte(hash), []byte(password)) == nil
	a.mu.Lock()
	defer a.mu.Unlock()
	now := a.h.now().Unix() / 30
	for step := now - 1; step <= now+1; step++ {
		want := totp(secret, step)
		if want != "" && step > a.lastStep && subtle.ConstantTimeCompare([]byte(want), []byte(code)) == 1 {
			if okPassword {
				a.lastStep = step
			}
			return okPassword
		}
	}
	return false
}

func (a *admin) loginPage(w http.ResponseWriter, r *http.Request) {
	a.render(w, http.StatusOK, "login", session{}, map[string]any{"NotSetUp": a.h.store.setting("admin_password") == ""})
}

func (a *admin) login(w http.ResponseWriter, r *http.Request) {
	if !a.h.allow(r, "login", 6, 15*time.Minute) || !a.h.limits.allow("login|all", 60, 15*time.Minute, a.h.now()) {
		a.render(w, http.StatusTooManyRequests, "login", session{}, map[string]any{"Error": "Too many tries. Wait 15 minutes."})
		return
	}
	if !a.checkLogin(r.PostFormValue("password"), strings.TrimSpace(r.PostFormValue("code"))) {
		a.h.store.log("Failed sign-in", a.h.now())
		a.render(w, http.StatusUnauthorized, "login", session{}, map[string]any{"Error": "Wrong password or code."})
		return
	}
	token := randomToken()
	a.mu.Lock()
	for k, s := range a.sessions {
		if a.h.now().After(s.expires) {
			delete(a.sessions, k)
		}
	}
	a.sessions[hashToken(token)] = session{csrf: randomToken(), expires: a.h.now().Add(sessionLife)}
	a.mu.Unlock()
	a.h.store.log("Signed in", a.h.now())
	http.SetCookie(w, &http.Cookie{Name: cookieName, Value: token, Path: "/", MaxAge: int(sessionLife.Seconds()), Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode})
	http.Redirect(w, r, "/admin", http.StatusSeeOther)
}

func (a *admin) logout(w http.ResponseWriter, r *http.Request, _ session) {
	if c, err := r.Cookie(cookieName); err == nil {
		a.mu.Lock()
		delete(a.sessions, hashToken(c.Value))
		a.mu.Unlock()
	}
	http.SetCookie(w, &http.Cookie{Name: cookieName, Path: "/", MaxAge: -1, Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode})
	http.Redirect(w, r, "/admin/login", http.StatusSeeOther)
}

// guard needs a session for every page, and the page's secret for every change.
func (a *admin) guard(next adminHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var s session
		if c, err := r.Cookie(cookieName); err == nil {
			a.mu.Lock()
			s = a.sessions[hashToken(c.Value)]
			a.mu.Unlock()
		}
		if s.csrf == "" || a.h.now().After(s.expires) {
			http.Redirect(w, r, "/admin/login", http.StatusSeeOther)
			return
		}
		if r.Method == http.MethodPost && subtle.ConstantTimeCompare([]byte(r.PostFormValue("csrf")), []byte(s.csrf)) != 1 {
			http.Error(w, "This page is out of date. Go back and reload it.", http.StatusForbidden)
			return
		}
		next(w, r, s)
	}
}

func (a *admin) problem(w http.ResponseWriter, err error) {
	if errors.Is(err, errNotFound) {
		http.Error(w, "Not found", http.StatusNotFound)
		return
	}
	log.Printf("admin: %v", err)
	http.Error(w, "Something went wrong. See the server log.", http.StatusInternalServerError)
}

// ---- pages ----

func (a *admin) overview(w http.ResponseWriter, r *http.Request, s session) {
	c, err1 := a.h.store.counts(a.h.now())
	nodes, err2 := a.h.store.nodes()
	threads, err3 := a.h.store.threads()
	if err := errors.Join(err1, err2, err3); err != nil {
		a.problem(w, err)
		return
	}
	online, connected, waiting, late := 0, 0, 0, 0
	for _, n := range nodes {
		if n.Online(a.h.now()) {
			online++
			connected += n.Active
		}
	}
	for _, t := range threads {
		if t.Waiting {
			waiting++
		}
		if t.Late(a.h.now()) {
			late++
		}
	}
	a.render(w, http.StatusOK, "overview", s, map[string]any{"Counts": c, "Nodes": nodes, "Online": online, "Connected": connected, "Waiting": waiting, "Late": late})
}

func (a *admin) servers(w http.ResponseWriter, r *http.Request, s session) {
	nodes, err := a.h.store.nodes()
	if err != nil {
		a.problem(w, err)
		return
	}
	a.render(w, http.StatusOK, "servers", s, map[string]any{"Nodes": nodes, "Cities": cityNames(), "Error": r.URL.Query().Get("error")})
}

var hostPattern = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$`)

func (a *admin) addServer(w http.ResponseWriter, r *http.Request, s session) {
	name, host := r.PostFormValue("city"), strings.TrimSpace(r.PostFormValue("host"))
	if _, ok := cities[name]; !ok || !hostPattern.MatchString(host) {
		http.Redirect(w, r, "/admin/servers?error="+url.QueryEscape("Pick a city and enter an IP address or host name."), http.StatusSeeOther)
		return
	}
	_, token, err := a.h.store.addNode(name, host, 51820)
	if err != nil {
		a.problem(w, err)
		return
	}
	a.h.store.log("Added server "+name+" "+host, a.h.now())
	a.showInstall(w, s, name, token)
}

func (a *admin) showInstall(w http.ResponseWriter, s session, name, token string) {
	u := a.h.cfg.PublicURL
	a.render(w, http.StatusOK, "server_added", s, map[string]any{"City": name,
		"Command": fmt.Sprintf("curl -fsSL %s/install.sh | sudo bash -s -- %s %s", u, u, token)})
}

func (a *admin) changeServer(w http.ResponseWriter, r *http.Request, s session) {
	id, action := r.PathValue("id"), r.PathValue("action")
	name := ""
	nodes, err := a.h.store.nodes()
	for _, n := range nodes {
		if n.ID == id {
			name = n.City + " " + n.Host
		}
	}
	if err == nil && name == "" {
		err = errNotFound
	}
	if err == nil {
		switch action {
		case "on", "off":
			err = a.h.store.enableNode(id, action == "on")
		case "delete":
			err = a.h.store.deleteNode(id)
		case "token":
			var token string
			if token, err = a.h.store.newNodeToken(id); err == nil {
				a.h.store.log("New install command for "+name, a.h.now())
				a.showInstall(w, s, name, token)
				return
			}
		default:
			err = errNotFound
		}
	}
	if err != nil {
		a.problem(w, err)
		return
	}
	a.h.store.log("Server "+name+": "+action, a.h.now())
	a.h.changes.notify()
	http.Redirect(w, r, "/admin/servers", http.StatusSeeOther)
}

func (a *admin) customers(w http.ResponseWriter, r *http.Request, s session) {
	if q := strings.TrimSpace(r.URL.Query().Get("q")); q != "" {
		if _, err := a.h.store.customer(q); err == nil {
			http.Redirect(w, r, "/admin/customers/"+url.PathEscape(q), http.StatusSeeOther)
			return
		}
		a.render(w, http.StatusOK, "customers", s, map[string]any{"Query": q})
		return
	}
	list, err := a.h.store.customers(200)
	if err != nil {
		a.problem(w, err)
		return
	}
	a.render(w, http.StatusOK, "customers", s, map[string]any{"Customers": list})
}

func (a *admin) customer(w http.ResponseWriter, r *http.Request, s session) {
	c, err := a.h.store.customer(r.PathValue("id"))
	if err != nil {
		a.problem(w, err)
		return
	}
	devices, err1 := a.h.store.devices(c.ID)
	messages, err2 := a.h.store.messages(c.ID)
	if err := errors.Join(err1, err2); err != nil {
		a.problem(w, err)
		return
	}
	a.render(w, http.StatusOK, "customer", s, map[string]any{"C": c, "Active": c.Active(a.h.now()), "Devices": devices, "Messages": messages})
}

func (a *admin) support(w http.ResponseWriter, r *http.Request, s session) {
	threads, err := a.h.store.threads()
	if err != nil {
		a.problem(w, err)
		return
	}
	a.render(w, http.StatusOK, "support", s, map[string]any{"Threads": threads})
}

func (a *admin) replyToCustomer(w http.ResponseWriter, r *http.Request, s session) {
	id, text := r.PathValue("id"), strings.TrimSpace(r.PostFormValue("text"))
	if text != "" && utf8.RuneCountInString(text) <= 4000 {
		if _, err := a.h.store.customer(id); err != nil {
			a.problem(w, err)
			return
		}
		if err := a.h.store.addMessage(id, text, true, a.h.now()); err != nil {
			a.problem(w, err)
			return
		}
		a.h.store.log("Answered a support message", a.h.now())
	}
	http.Redirect(w, r, "/admin/customers/"+url.PathEscape(id)+"#end", http.StatusSeeOther)
}

func (a *admin) deleteCustomer(w http.ResponseWriter, r *http.Request, s session) {
	if err := a.h.store.deleteCustomer(r.PathValue("id")); err != nil {
		a.problem(w, err)
		return
	}
	a.h.store.log("Deleted a customer's data", a.h.now()) // no number here: deleted means deleted
	a.h.changes.notify()
	http.Redirect(w, r, "/admin/customers", http.StatusSeeOther)
}

func (a *admin) deleteDevice(w http.ResponseWriter, r *http.Request, s session) {
	id := r.PathValue("id")
	if err := a.h.store.deleteDevice(id, r.PathValue("device")); err != nil {
		a.problem(w, err)
		return
	}
	a.h.store.log("Removed a device", a.h.now())
	a.h.changes.notify()
	http.Redirect(w, r, "/admin/customers/"+url.PathEscape(id), http.StatusSeeOther)
}

func (a *admin) audit(w http.ResponseWriter, r *http.Request, s session) {
	list, err := a.h.store.auditLog()
	if err != nil {
		a.problem(w, err)
		return
	}
	a.render(w, http.StatusOK, "audit", s, map[string]any{"Log": list})
}
