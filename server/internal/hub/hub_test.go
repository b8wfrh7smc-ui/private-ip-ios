package hub

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"regexp"
	"strings"
	"testing"
	"time"

	"privateip/internal/fakeapple"
)

type fixture struct {
	*testing.T
	h     *Hub
	apple *fakeapple.Apple
	web   http.Handler
	clock time.Time
}

func setup(t *testing.T) *fixture {
	apple := fakeapple.New(true)
	h, err := New(Config{DB: t.TempDir() + "/hub.db", BundleID: "com.example.privateip", PublicURL: "https://hub.test", AppleRoot: apple.Root})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { h.Close() })
	f := &fixture{T: t, h: h, apple: apple, web: h.Handler(), clock: time.Now()}
	h.now = func() time.Time { return f.clock }
	return f
}

func (f *fixture) call(method, path, token string, body any) (int, map[string]any) {
	f.Helper()
	b, _ := json.Marshal(body)
	r := httptest.NewRequest(method, path, bytes.NewReader(b))
	r.Header.Set("Authorization", "Bearer "+token)
	w := httptest.NewRecorder()
	f.web.ServeHTTP(w, r)
	out := map[string]any{}
	json.Unmarshal(w.Body.Bytes(), &out)
	return w.Code, out
}

func (f *fixture) want(code int, got int, body map[string]any) {
	f.Helper()
	if code != got {
		f.Fatalf("want %d, got %d %v", code, got, body)
	}
}

func key(n int) string {
	b := make([]byte, 32)
	b[0], b[1] = byte(n), byte(n>>8)
	return base64.StdEncoding.EncodeToString(b)
}

func (f *fixture) purchase(id string, days int) string {
	return f.apple.Sign(fakeapple.Purchase(id, f.clock.AddDate(0, 0, days), f.clock))
}

func (f *fixture) register(id string, k int) string {
	f.Helper()
	code, out := f.call("POST", "/v1/devices", "", map[string]any{"transaction": f.purchase(id, 30), "publicKey": key(k), "name": "Ann's iPhone"})
	f.want(201, code, out)
	return out["token"].(string)
}

func TestOnlyApplesSignatureIsAccepted(t *testing.T) {
	f := setup(t)
	try := func(name, jws string, want int) {
		t.Helper()
		if code, out := f.call("POST", "/v1/devices", "", map[string]any{"transaction": jws, "publicKey": key(1)}); code != want {
			t.Errorf("%s: want %d got %d %v", name, want, code, out)
		}
	}
	good := f.purchase("1", 30)
	parts := strings.Split(good, ".")
	forged, _ := json.Marshal(fakeapple.Purchase("2", f.clock.AddDate(9, 0, 0), f.clock))
	none := base64.RawURLEncoding.EncodeToString([]byte(`{"alg":"none"}`))

	try("empty", "", 403)
	try("changed text", parts[0]+"."+base64.RawURLEncoding.EncodeToString(forged)+"."+parts[2], 403)
	try("alg none", none+"."+parts[1]+".", 403)
	try("other root", fakeapple.New(true).Sign(fakeapple.Purchase("1", f.clock.AddDate(0, 1, 0), f.clock)), 403)
	unmarked := fakeapple.New(false)
	f.h.apple.root = unmarked.Root
	try("right root, not an App Store certificate", unmarked.Sign(fakeapple.Purchase("1", f.clock.AddDate(0, 1, 0), f.clock)), 403)
	f.h.apple.root = f.apple.Root
	other := fakeapple.Purchase("1", f.clock.AddDate(0, 1, 0), f.clock)
	other["bundleId"] = "com.other.app"
	try("other app", f.apple.Sign(other), 403)
	try("ended plan", f.purchase("3", -10), 402)
	try("good", good, 201)
	if appleRootG3 != "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179" {
		t.Error("the Apple root was changed")
	}
}

func TestDeviceLimitAndIsolation(t *testing.T) {
	f := setup(t)
	var tokens []string
	for i := range 5 {
		tokens = append(tokens, f.register("1", i+1))
	}
	code, out := f.call("POST", "/v1/devices", "", map[string]any{"transaction": f.purchase("1", 30), "publicKey": key(6)})
	f.want(409, code, out)
	full := out["devices"].([]any)
	if len(full) != 5 {
		t.Fatalf("someone at the limit must see their devices: %v", out)
	}
	// Swapping one device for another works, but not with another customer's device.
	victim := f.register("9", 90)
	_, mine := f.call("GET", "/v1/devices", victim, nil)
	code, _ = f.call("POST", "/v1/devices", "", map[string]any{"transaction": f.purchase("1", 30), "publicKey": key(6), "replace": mine["devices"].([]any)[0].(map[string]any)["id"]})
	f.want(409, code, nil)
	code, _ = f.call("GET", "/v1/devices", victim, nil)
	f.want(200, code, nil)
	f.call("DELETE", "/v1/account", victim, nil)
	code, _ = f.call("POST", "/v1/devices", "", map[string]any{"transaction": f.purchase("1", 30), "publicKey": key(6), "replace": full[4].(map[string]any)["id"]})
	f.want(201, code, nil)
	// Registering the same device again is fine, and replaces its token.
	again := f.register("1", 1)
	code, _ = f.call("GET", "/v1/devices", tokens[0], nil)
	f.want(401, code, nil)
	code, out = f.call("GET", "/v1/devices", again, nil)
	f.want(200, code, out)
	list := out["devices"].([]any)
	if len(list) != 5 || list[0].(map[string]any)["name"] != "iPhone" {
		t.Fatalf("personal device names must not be kept: %v", list)
	}
	// Another customer can neither take the key nor remove the device.
	stranger := f.register("2", 50)
	code, _ = f.call("POST", "/v1/devices", "", map[string]any{"transaction": f.purchase("2", 30), "publicKey": key(2)})
	f.want(409, code, nil)
	id := list[1].(map[string]any)["id"].(string)
	code, _ = f.call("DELETE", "/v1/devices/"+id, stranger, nil)
	f.want(404, code, nil)
	code, _ = f.call("DELETE", "/v1/devices/"+id, again, nil)
	f.want(204, code, nil)
	// The free address is used again, and no two devices share one.
	f.register("1", 7)
	all, _ := f.h.store.activeDevices(f.clock)
	seen := map[string]bool{}
	for _, d := range all {
		if seen[d.IPv4()] {
			t.Fatal("shared address " + d.IPv4())
		}
		seen[d.IPv4()] = true
	}
	if len(all) != 6 || !seen["10.66.0.2"] || !seen["10.66.0.7"] {
		t.Fatalf("addresses: %v", seen)
	}
}

func TestRefundsRenewalsAndReplays(t *testing.T) {
	f := setup(t)
	old := f.purchase("1", 30)
	token := f.register("1", 1)
	active := func() int { d, _ := f.h.store.activeDevices(f.clock); return len(d) }

	f.clock = f.clock.Add(time.Hour)
	refund := fakeapple.Purchase("1", f.clock.AddDate(0, 0, 30), f.clock)
	refund["revocationDate"] = f.clock.UnixMilli()
	note := f.apple.Sign(map[string]any{"signedDate": f.clock.UnixMilli(), "notificationType": "REFUND", "data": map[string]any{"signedTransactionInfo": f.apple.Sign(refund)}})
	code, _ := f.call("POST", "/apple/notifications", "", map[string]any{"signedPayload": note})
	f.want(200, code, nil)
	if active() != 0 {
		t.Fatal("refunded customer can still connect")
	}
	code, out := f.call("POST", "/v1/plan", token, map[string]any{"transaction": old})
	if f.want(200, code, out); out["active"] != false || active() != 0 {
		t.Fatal("an old receipt undid a refund")
	}

	f.clock = f.clock.Add(time.Hour)
	code, out = f.call("POST", "/v1/plan", token, map[string]any{"transaction": f.purchase("1", 5)})
	if f.want(200, code, out); active() != 1 {
		t.Fatal("buying again did not work")
	}
	f.clock = f.clock.AddDate(0, 0, 5).Add(23 * time.Hour)
	if active() != 1 {
		t.Fatal("no time for Apple to confirm the renewal")
	}
	f.clock = f.clock.Add(2 * time.Hour)
	if active() != 0 {
		t.Fatal("ended plan can still connect")
	}
	code, _ = f.call("POST", "/v1/plan", token, map[string]any{"transaction": f.purchase("2", 5)})
	f.want(403, code, nil)
	// A failed card gets Apple's extra days.
	f.clock = f.clock.Add(time.Hour)
	grace := f.apple.Sign(map[string]any{"signedDate": f.clock.UnixMilli(), "data": map[string]any{"signedTransactionInfo": f.purchase("1", -2),
		"signedRenewalInfo": f.apple.Sign(map[string]any{"signedDate": f.clock.UnixMilli(), "gracePeriodExpiresDate": f.clock.AddDate(0, 0, 10).UnixMilli()})}})
	f.call("POST", "/apple/notifications", "", map[string]any{"signedPayload": grace})
	if active() != 1 {
		t.Fatal("cut off during Apple's extra days")
	}
	// Unknown customer: Apple's message must not create one.
	stranger := f.apple.Sign(map[string]any{"signedDate": f.clock.UnixMilli(), "data": map[string]any{"signedTransactionInfo": f.purchase("77", 5)}})
	f.call("POST", "/apple/notifications", "", map[string]any{"signedPayload": stranger})
	if _, err := f.h.store.customer("77"); err == nil {
		t.Fatal("created a customer from a notification")
	}
}

func TestSupportAndDeleteMyData(t *testing.T) {
	f := setup(t)
	a, b := f.register("1", 1), f.register("2", 2)
	code, _ := f.call("POST", "/v1/messages", a, map[string]any{"text": "  hello  "})
	f.want(201, code, nil)
	for _, bad := range []string{"", "   ", strings.Repeat("x", 2001)} {
		code, _ = f.call("POST", "/v1/messages", a, map[string]any{"text": bad})
		f.want(400, code, nil)
	}
	_, out := f.call("GET", "/v1/messages", b, nil)
	if len(out["messages"].([]any)) != 0 {
		t.Fatal("customers can read each other's messages")
	}
	f.h.store.addMessage("2", "first", false, f.clock.Add(-13*time.Hour))
	f.h.store.addMessage("2", "second", false, f.clock)
	th, err := f.h.store.threads()
	if err != nil || len(th) != 2 || th[0].CustomerID != "2" || !th[0].Late(f.clock) || th[1].Late(f.clock) {
		t.Fatalf("longest waiting goes first: %+v %v", th, err)
	}
	f.h.store.addMessage("2", "answer", true, f.clock)
	if th, _ = f.h.store.threads(); th[0].CustomerID != "1" || th[1].Waiting {
		t.Fatalf("answered goes last: %+v", th)
	}

	code, _ = f.call("DELETE", "/v1/account", a, nil)
	f.want(204, code, nil)
	code, _ = f.call("GET", "/v1/messages", a, nil)
	f.want(401, code, nil)
	for _, table := range []string{"customers WHERE id='1'", "devices WHERE customer_id='1'", "messages WHERE customer_id='1'"} {
		var n int
		f.h.store.db.QueryRow("SELECT COUNT(*) FROM " + table).Scan(&n)
		if n != 0 {
			t.Errorf("left behind in %s", table)
		}
	}
}

func TestCleanUp(t *testing.T) {
	f := setup(t)
	f.register("1", 1)
	f.h.store.addMessage("1", "old", false, f.clock)
	f.clock = f.clock.AddDate(0, 0, 91)
	f.register("2", 2)
	if err := f.h.store.cleanUp(f.clock); err != nil {
		t.Fatal(err)
	}
	if m, _ := f.h.store.messages("1"); len(m) != 0 {
		t.Error("old messages stay")
	}
	if _, err := f.h.store.customer("1"); err != nil {
		t.Error("deleted a customer too early")
	}
	f.clock = f.clock.AddDate(0, 0, 60)
	f.h.store.cleanUp(f.clock)
	if _, err := f.h.store.customer("1"); err == nil {
		t.Error("old customer stays")
	}
}

func TestNodeSync(t *testing.T) {
	f := setup(t)
	id, token, _ := f.h.store.addNode("Amsterdam", "203.0.113.9", 51820)
	_, out := f.call("GET", "/v1/servers", "", nil)
	if len(out["servers"].([]any)) != 0 {
		t.Fatal("shows a server that never came online")
	}
	code, _ := f.call("POST", "/node/report", "wrong", map[string]any{"publicKey": key(9)})
	f.want(401, code, nil)
	code, _ = f.call("POST", "/node/report", token, map[string]any{"publicKey": key(9), "load": 7, "active": 3})
	f.want(204, code, nil)
	_, out = f.call("GET", "/v1/servers", "", nil)
	s := out["servers"].([]any)[0].(map[string]any)
	if s["city"] != "Amsterdam" || s["load"] != 1.0 || s["region"] != "Europe" {
		t.Fatalf("%v", s)
	}

	peers := func(tag string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("GET", "/node/peers", nil)
		r.Header.Set("Authorization", "Bearer "+token)
		r.Header.Set("If-None-Match", tag)
		w := httptest.NewRecorder()
		f.web.ServeHTTP(w, r)
		return w
	}
	first := peers("")
	if !strings.Contains(first.Body.String(), `"peers":[]`) {
		t.Fatal(first.Body.String())
	}
	got := make(chan string, 1)
	go func() { got <- peers(first.Header().Get("ETag")).Body.String() }()
	time.Sleep(100 * time.Millisecond)
	start := time.Now()
	f.register("1", 1)
	select {
	case body := <-got:
		if !strings.Contains(body, key(1)) || time.Since(start) > 2*time.Second {
			t.Fatal(body)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("a new device had to wait")
	}
	f.h.store.enableNode(id, false)
	if !strings.Contains(peers("").Body.String(), `"peers":[]`) {
		t.Fatal("a server that is turned off still lets people in")
	}
	f.h.store.enableNode(id, true)
	f.clock = f.clock.Add(time.Minute)
	_, out = f.call("GET", "/v1/servers", "", nil)
	if len(out["servers"].([]any)) != 0 {
		t.Fatal("shows a server that stopped answering")
	}
}

func TestLimits(t *testing.T) {
	f := setup(t)
	var code int
	for range 21 {
		code, _ = f.call("POST", "/v1/devices", "", map[string]any{"transaction": "x", "publicKey": key(1)})
	}
	f.want(429, code, nil)
	l := newLimiter()
	if !l.allow("a", 1, time.Minute, f.clock) || l.allow("a", 1, time.Minute, f.clock) || !l.allow("b", 1, time.Minute, f.clock) || !l.allow("a", 1, time.Minute, f.clock.Add(2*time.Minute)) {
		t.Fatal("limiter")
	}
}

// ---- admin panel ----

func TestTOTPMatchesTheStandard(t *testing.T) {
	const secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ" // RFC 6238, appendix B
	for at, want := range map[int64]string{59: "287082", 1111111109: "081804", 1234567890: "005924", 20000000000: "353130"} {
		if got := totp(secret, at/30); got != want {
			t.Errorf("%d: %s, want %s", at, got, want)
		}
	}
	if totp("", 1) != "" {
		t.Error("no secret must mean no code")
	}
}

type browser struct {
	f      *fixture
	cookie *http.Cookie
}

func (b *browser) do(method, path string, form url.Values) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(form.Encode()))
	r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	if b.cookie != nil {
		r.AddCookie(b.cookie)
	}
	w := httptest.NewRecorder()
	b.f.web.ServeHTTP(w, r)
	for _, c := range w.Result().Cookies() {
		b.cookie = c
	}
	return w
}

func TestAdminPanel(t *testing.T) {
	f := setup(t)
	b := &browser{f: f}
	for _, p := range []string{"/admin", "/admin/servers", "/admin/customers", "/admin/customers/1", "/admin/support", "/admin/audit"} {
		if w := b.do("GET", p, nil); w.Code != 303 || w.Header().Get("Location") != "/admin/login" {
			t.Fatalf("%s is open: %d", p, w.Code)
		}
	}
	if w := b.do("POST", "/admin/login", url.Values{"password": {""}, "code": {""}}); w.Code != 401 {
		t.Fatal("signed in before an admin exists")
	}
	if _, err := f.h.SetAdmin("short"); err == nil {
		t.Fatal("short password accepted")
	}
	secret, err := f.h.SetAdmin("correct horse battery")
	if err != nil {
		t.Fatal(err)
	}
	code := func() string { return totp(secret, f.clock.Unix()/30) }
	login := func(p, c string) int {
		return b.do("POST", "/admin/login", url.Values{"password": {p}, "code": {c}}).Code
	}
	if login("wrong password!", code()) != 401 || login("correct horse battery", "000000") != 401 {
		t.Fatal("bad login accepted")
	}
	if login("correct horse battery", code()) != 303 {
		t.Fatal("good login refused")
	}
	if c := b.cookie; !c.Secure || !c.HttpOnly || c.SameSite != http.SameSiteStrictMode {
		t.Fatalf("weak cookie %+v", c)
	}
	if (&browser{f: f}).do("POST", "/admin/login", url.Values{"password": {"correct horse battery"}, "code": {code()}}).Code != 401 {
		t.Fatal("a 2FA code worked twice")
	}

	token := f.register("555", 1)
	f.call("POST", "/v1/messages", token, map[string]any{"text": "<script>alert(1)</script>"})
	page := func(p, want string) string {
		t.Helper()
		w := b.do("GET", p, nil)
		if body := w.Body.String(); w.Code != 200 || !strings.Contains(body, want) || strings.Contains(body, "<script>") || !strings.HasSuffix(strings.TrimSpace(body), "</html>") {
			t.Fatalf("%s: %d, want %q in\n%s", p, w.Code, want, body)
		}
		if !strings.Contains(w.Header().Get("Content-Security-Policy"), "default-src 'none'") {
			t.Fatal("no content policy")
		}
		return w.Body.String()
	}
	csrf := regexp.MustCompile(`name="csrf" value="([^"]+)"`).FindStringSubmatch(page("/admin", "active plans"))[1]

	if b.do("POST", "/admin/servers", url.Values{"city": {"Paris"}, "host": {"203.0.113.5"}}).Code != 403 {
		t.Fatal("change without the page's secret")
	}
	form := func(kv ...string) url.Values {
		v := url.Values{"csrf": {csrf}}
		for i := 0; i < len(kv); i += 2 {
			v.Set(kv[i], kv[i+1])
		}
		return v
	}
	for _, host := range []string{"", "a b", "x;reboot", "$(id)", "-x"} {
		if w := b.do("POST", "/admin/servers", form("city", "Paris", "host", host)); w.Code != 303 {
			t.Fatalf("bad host %q accepted", host)
		}
	}
	w := b.do("POST", "/admin/servers", form("city", "Paris", "host", "203.0.113.5"))
	if !strings.Contains(w.Body.String(), "curl -fsSL https://hub.test/install.sh | sudo bash -s -- https://hub.test ") {
		t.Fatal(w.Body.String())
	}
	page("/admin/servers", "203.0.113.5")
	nodes, _ := f.h.store.nodes()
	if len(nodes) != 1 {
		t.Fatalf("%d servers", len(nodes))
	}
	f.h.store.reportNode(nodes[0].ID, key(3), .42, 120, 7, f.clock)
	page("/admin", "42%")
	for _, action := range []string{"off", "on", "token"} {
		if c := b.do("POST", "/admin/servers/"+nodes[0].ID+"/"+action, form()).Code; c != 303 && c != 200 {
			t.Fatal(action, c)
		}
	}
	page("/admin/support", "Waiting")
	page("/admin/customers", "555")
	page("/admin/customers/555", "&lt;script&gt;")
	b.do("POST", "/admin/customers/555/reply", form("text", "We are on it"))
	_, out := f.call("GET", "/v1/messages", token, nil)
	if m := out["messages"].([]any); len(m) != 2 || m[1].(map[string]any)["fromSupport"] != true {
		t.Fatalf("answer did not reach the app: %v", m)
	}
	page("/admin/support", "Answered")
	if b.do("POST", "/admin/customers/555/delete", form()).Code != 303 {
		t.Fatal("delete")
	}
	if strings.Contains(page("/admin/audit", "Deleted a customer"), "555") {
		t.Fatal("the log keeps a deleted customer's number")
	}
	b.do("POST", "/admin/servers/"+nodes[0].ID+"/delete", form())
	page("/admin/servers", "No servers yet")
	old := *b.cookie
	b.do("POST", "/admin/logout", form())
	b.cookie = &old
	if b.do("GET", "/admin", nil).Code != 303 {
		t.Fatal("still signed in after signing out")
	}
	b.cookie = nil
	last := 0
	for range 7 {
		last = login("nope nope nope", "123456")
	}
	if last != 429 {
		t.Fatal("no limit on tries")
	}
}

func TestErrorsStayPrivate(t *testing.T) {
	f := setup(t)
	f.h.store.db.Close()
	r := httptest.NewRequest("GET", "/v1/servers", nil)
	w := httptest.NewRecorder()
	f.web.ServeHTTP(w, r)
	b, _ := io.ReadAll(w.Body)
	if w.Code != 500 || strings.TrimSpace(string(b)) != `{"error":"server_error"}` {
		t.Fatal(w.Code, string(b))
	}
}

func BenchmarkPeerList(b *testing.B) {
	t := &testing.T{}
	_ = t
	h, _ := New(Config{DB: b.TempDir() + "/h.db"})
	id, _, _ := h.store.addNode("Paris", "h", 1)
	for i := range 3000 {
		h.store.saveCustomer(customer{ID: fmt.Sprint(i), Product: "privateip.yearly", Expires: time.Now().AddDate(1, 0, 0), SignedAt: 1})
		h.store.addDevice(fmt.Sprint(i), "iPhone", key(i+1), time.Now())
	}
	b.ResetTimer()
	for range b.N {
		h.peerList(id)
	}
}
