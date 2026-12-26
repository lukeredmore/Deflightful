# Automatic Gmail Flight Import

Forward airline confirmation emails and `.pkpass` boarding passes straight to your Soma Flight account without using the iOS Share Sheet.

> [!NOTE]
> **Privacy & Access:** You run the Apps Script inside **your own** Google account. Soma Flight never requests Gmail OAuth access or reads your inbox.

## 1. Deploy the Edge Function (Owner Step)

Deploying `email-inbound` and setting secrets on your hosted Supabase project is an explicit owner step:

```bash
supabase functions deploy email-inbound --no-verify-jwt
supabase secrets set \
  EMAIL_INBOUND_SECRET="$(openssl rand -hex 32)" \
  EMAIL_INBOUND_USER_ID="<your-supabase-auth-user-uuid>"
```

- `EMAIL_INBOUND_SECRET`: shared bearer secret checked in constant time by `email-inbound`.
- `EMAIL_INBOUND_USER_ID`: target Supabase `auth.users` UUID to auto-follow parsed upcoming flights for.

## 2. Set Up the Gmail Apps Script

1. Open [script.google.com](https://script.google.com/) and create a **New project**.
2. Paste the contents of [`Scripts/gmail-flight-forwarder.gs`](../../Scripts/gmail-flight-forwarder.gs) into `Code.gs`.
3. Open **Project Settings → Script Properties** and add:
   - `EMAIL_INBOUND_URL`: `https://<your-project-ref>.supabase.co/functions/v1/email-inbound`
   - `EMAIL_INBOUND_SECRET`: the same secret you set in step 1
   - *(Optional)* `EMAIL_INBOUND_QUERY`: custom Gmail search query (for example `label:Flights-ToImport`)
4. Run `forwardFlightEmails` once manually to grant your script permission to read Gmail and make external HTTP requests.
5. Open **Triggers → Add Trigger**:
   - Function: `forwardFlightEmails`
   - Event source: **Time-driven** (e.g. every 5 or 15 minutes)

Processed threads are labeled `Flights/Imported` so they are never forwarded twice.

## What Gets Imported

- `schema.org/FlightReservation` JSON-LD and microdata
- Plain text, HTML, and extracted PDF text fallback
- Apple Wallet `.pkpass` attachments (`pass.json` + IATA BCBP `M1...` barcode)

Upcoming legs are matched against the configured flight status provider, auto-followed on `user_flights` (with alerts enabled when AeroAPI is active), and populated with booking reference, seat, cabin class, and boarding pass barcode notes.
