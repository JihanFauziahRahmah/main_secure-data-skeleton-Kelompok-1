// TASK A4, A5, A6 — authentication, authorization and accounting middleware. YOURS.
package middleware

import (
	"net/http"

	"onprem_release/internal/httpx"
	"onprem_release/internal/store"
)

// TASK A4 — AuthN.
//
// Read "Authorization: Bearer <token>", validate it with auth.ValidateToken, make sure
// the user STILL EXISTS (s.GetUserByID), put a model.UserContext into the request
// context (model.ContextWithUser), then call next. On any problem answer 401 with a
// generic message. The role must come from the database, not from the token.

func bearerToken(r *http.Request) (string, bool) {
	parts := strings.SplitN(strings.TrimSpace(r.Header.Get("Authorization")), " ", 2)
	if len(parts) != 2 || !strings.EqualFold(parts[0], "Bearer") {
		return "", false
	}
	tok := strings.TrimSpace(parts[1])
	return tok, tok != ""
}

// Accounting hook: after the user is VERIFIED, fill the audit info of the request so the
// Audit middleware can log who it was:
//   if info := model.AuditInfoFromContext(ctx); info != nil { id := user.ID; info.UserID = &id; info.Username = user.Username }
// Never copy a username from an unverified token into the log.
func AuthN(s *store.Store) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			deny := func() { httpx.Error(w, http.StatusUnauthorized, "unauthorized") }

			tok, ok := bearerToken(r)
			if !ok {
				deny()
				return
			}
			claims, err := auth.ValidateToken(tok)
			if err != nil || claims == nil {
				deny()
				return
			}
			user, err := s.GetUserByID(r.Context(), claims.UserID)
			if err != nil || user == nil {
				deny()
				return
			}

			ctx := model.ContextWithUser(r.Context(), model.UserContext{
				ID:       user.ID,
				Username: user.Username,
				Role:     user.Role, // dari DB
			})
			// hanya user yang sudah TERVERIFIKASI yang dicatat di audit log
			if info := model.AuditInfoFromContext(ctx); info != nil {
				id := user.ID
				info.UserID = &id
				info.Username = user.Username
			}
			next.ServeHTTP(w, r.WithContext(ctx))
		})
	}
}
