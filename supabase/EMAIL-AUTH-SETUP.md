# LearnCodz email authentication

## Apply the branded templates

In Supabase > Authentication > Emails > Templates:

1. Confirm sign up: subject `Confirm your email for LearnCodz`. Paste the complete contents of `email-templates/confirm-signup.html` into the body and save.
2. Reset password: subject `Reset your LearnCodz password`. Paste `email-templates/reset-password.html` into the body and save.

Keep `{{ .ConfirmationURL }}` unchanged. Supabase creates and verifies the action link. The logo is a public PNG on GitHub Pages at `/LearnCodz/assets/learncodz-logo.png`. Some clients block images, so the app name and action also appear as text. These emails contain no tracking pixels, scripts or external fonts.

## Redirects and delivery

Android signup, resend and recovery explicitly request `com.learncodz.app://login-callback/`. Keep this exact URL allowlisted in Authentication > URL Configuration. The mobile project currently uses the same URL as its default Site URL. Do not restore localhost:3000 for production emails. Web builds use their current page URL, which must be explicitly allowlisted if web sign-in is used. GitHub Pages hosts support pages, not the Flutter authentication callback.

Recovery uses Supabase PKCE. Request and open the reset link on the same device/browser. Do not disable email confirmation or token verification to bypass an expired link.

SMTP credentials remain private in Supabase; never add them to the app or this repository. Gmail delivery has been manually verified for confirmation email. Password recovery still needs a real inbox and device test after installing the updated app. Sending success only means the request was accepted, not that the message reached an inbox.

## Device acceptance checks

1. Resend for an unconfirmed account; check Inbox, Spam and Junk, then open the newest link and verify account sign-in.
2. Sign out, choose Forgot password, request an email and open its newest link on that phone. Set new password must appear before the dashboard.
3. Mismatching passwords must be rejected. Save matching passwords of at least eight characters; sign out and verify the new password works and the old one fails.
4. Cancel recovery must sign out. Expired links must not permit a password change. Restart during recovery must preserve the reset screen.
5. Sign in with Google and verify its email fills a blank profile email. Preserve manually edited profile contact details.

The UI uses a 60-second request cooldown; server-side Supabase and Gmail rate limits also apply. Check Auth logs for SMTP failures if mail stops arriving. Google App Passwords are revoked when the Google account password changes.
