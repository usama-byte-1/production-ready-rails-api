# Authentication and email verification

## Registration and verification

`POST /api/v1/auth/register` accepts an email and password. A valid registration
returns HTTP 202 with `{"status":"accepted"}` whether the normalized email is
new or already registered. It does not issue credentials. Duplicate registration
does not update the existing user's password or other attributes. Invalid input
returns the generic `registration_failed` validation response.

New accounts remain unverified and cannot log in or receive access or refresh
tokens until their email address is confirmed. A verification email is sent by
`EmailVerificationDeliveryJob`, which receives only the user ID. The job creates
a 256-bit random URL-safe token when it runs and stores only its HMAC-SHA256
digest. The raw token is placed in the URL fragment, not in the API response,
database, or Sidekiq arguments. Verification tokens expire after 24 hours and
are single-use. Successful confirmation sets `email_verified_at` and consumes all
outstanding verification tokens for the user. Expired, invalid, and reused tokens
receive the same generic error. Repeated resend requests return the same accepted
response; requests for unknown or already verified addresses do not send mail.

If mail delivery fails, the job invalidates the generated token, records only an
event and exception class, and re-raises. Sidekiq's configured retry behavior
then retries the job; a retry generates a fresh token. The endpoint responds
without waiting for SMTP. Development and test use Action Mailer's `:test`
adapter. Production uses configurable SMTP and requires `EMAIL_VERIFICATION_URL`
to be an HTTPS URL with a host and no embedded credentials. The frontend reads
the token from the URL fragment and submits it to
`POST /api/v1/auth/email-verification/confirm`.

Sidekiq performs up to ten retries by default using its exponential retry
schedule; `SIDEKIQ_MAX_RETRIES` configures that limit. Exhausted jobs move to the
Dead set for review and controlled replay. Job logs include identifiers, event,
and exception class only, never the token, email address, message body, or
exception message. Delivery is retryable but does not guarantee exactly-once
SMTP delivery. The job is enqueued after the account transaction commits; a
process crash between commit and enqueue can leave the email undispatched. The
user can recover by requesting verification delivery again. This flow uses that
resend path instead of a transactional outbox.

## Rate limits and error behavior

Redis-backed limits apply to registration and resend requests (10 per IP per 15
minutes and 3 per normalized email per hour), and confirmation requests (20 per
IP and 5 per token per 15 minutes). Rate-limit identifiers are HMAC-derived
before storage. A Redis failure fails the request closed. Valid new and duplicate
registrations and known and unknown resend requests share the same status and
body. Login uses a generic invalid-credentials response for missing, suspended,
inactive, and unverified accounts.

Password-reset behavior is unchanged: reset links are delivered synchronously,
reset tokens are stored as digests, expire after 30 minutes, and are single-use.
Password reset revokes existing sessions. See the README for access-token,
refresh-token, and absolute session lifetimes.

## Existing accounts

The schema migration marks users that existed before this workflow as verified
using their creation timestamp. This preserves their existing ability to log in;
only accounts registered after deployment must complete email verification.
