package middleware

import (
	"net/http"

	"onprem_release/internal/httpx"
	"onprem_release/internal/store"
)

// TASK A6 — accounting.
//
// Audit is the OUTERMOST middleware of a route, so it also records denied requests
// (401, 403) and login attempts (including 429).
//  1. create `info := &model.AuditInfo{}` and put it into the request context
//     (model.ContextWithAuditInfo) BEFORE calling next; AuthN and Login fill it in
//  2. wrap the ResponseWriter with httpx.NewStatusRecorder to learn the status code
//  3. after next has run, write one row with s.InsertAuditLog: user id and username
//     from info (empty when unknown), method, path, query, status code,
//     httpx.ClientIP(r) and the user agent. If writing fails, log it and carry on.
// Use context.WithoutCancel(r.Context()) so a client that disconnects does not lose the entry.
// audit_logs.username is VARCHAR(50): cut a longer attempted username to 50 characters,
// otherwise the INSERT fails and an attacker's login attempt disappears from the log.
// Never store a password or a token.
type statusWriter struct {
	http.ResponseWriter
	status      int
	wroteHeader bool
}

func (sw *statusWriter) WriteHeader(code int) {
	if !sw.wroteHeader {
		sw.status = code
		sw.wroteHeader = true
	}
	sw.ResponseWriter.WriteHeader(code)
}

func (sw *statusWriter) Write(b []byte) (int, error) {
	if !sw.wroteHeader {
		sw.WriteHeader(http.StatusOK)
	}
	return sw.ResponseWriter.Write(b)
}

const (
	maxUsernameLen = 50
	maxMethodLen   = 10
	maxIPLen       = 50
)

func truncateRunes(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n])
}

const redacted = "[REDACTED]"

// bentuk JWT: tiga segmen base64url, header selalu diawali "eyJ" ({"...).
var jwtLike = regexp.MustCompile(`eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]*`)

var sensitiveNames = []string{"pass", "pwd", "token", "secret", "key", "auth", "jwt", "bearer", "credential", "session"}

func redactText(s string) string { return jwtLike.ReplaceAllString(s, redacted) }

func isSensitiveName(name string) bool {
	n := strings.ToLower(name)
	for _, w := range sensitiveNames {
		if strings.Contains(n, w) {
			return true
		}
	}
	return false
}

func sanitizeQuery(raw string) string {
	if raw == "" {
		return ""
	}
	parts := strings.Split(raw, "&")
	for i, part := range parts {
		name, _, hasEq := strings.Cut(part, "=")
		if !hasEq {
			if len(part) > 20 {
				parts[i] = redacted
			}
			continue
		}
		n, err := url.QueryUnescape(name)
		if err != nil {
			n = name
		}
		if isSensitiveName(n) {
			parts[i] = name + "=" + redacted
		}
	}
	return redactText(strings.Join(parts, "&"))
}

func (sw *statusWriter) Unwrap() http.ResponseWriter { return sw.ResponseWriter }
func Audit(s *store.Store) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			info := &model.AuditInfo{}
			ctx := model.ContextWithAuditInfo(r.Context(), info)
			sw := &statusWriter{ResponseWriter: w, status: http.StatusOK}

			next.ServeHTTP(sw, r.WithContext(ctx))

			entry := model.AuditLog{
				UserID:     info.UserID,
				Username:   truncateRunes(redactText(info.Username), maxUsernameLen),
				Method:     truncateRunes(r.Method, maxMethodLen),
				Path:       redactText(r.URL.Path),
				Query:      sanitizeQuery(r.URL.RawQuery),
				StatusCode: sw.status,
				IPAddress:  truncateRunes(httpx.ClientIP(r), maxIPLen),
				UserAgent:  r.UserAgent(),
			}

			if err := s.InsertAuditLog(context.WithoutCancel(r.Context()), entry); err != nil {
				log.Printf("audit: gagal menulis log: %v", err)
			}
		})
	}
}
