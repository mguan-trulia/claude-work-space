# Gmail → "Organic Search" leakage: how to test it and how to size it

Some traffic that our analytics buckets as **SEO / Organic Search** is actually people
clicking links inside **Gmail on non-Chrome browsers**. This kit explains why it
happens, gives a 30-minute manual test to prove it, and provides SQL templates to
estimate how big the leak is on an ongoing basis.

---

## 1. Why it happens

Gmail's web UI (`mail.google.com`) rewrites every link in an email body with a
Google redirector URL (visible as the `data-saferedirecturl` attribute):

```
https://www.google.com/url?q=<original-link>&source=gmail&ust=<ts>&usg=<sig>
```

What happens on click depends on the browser:

| Where the click happens | Path taken | Referrer seen by our site | Channel we assign (no UTMs on link) |
|---|---|---|---|
| Gmail web, **Chrome** | direct navigation, referrer suppressed | *(empty)* | **Direct** |
| Gmail web, **Firefox / Safari / Edge** | via `google.com/url` interstitial | `https://www.google.com/` (sometimes `https://www.google.com/url`) | **Organic Search** ← the leak |
| Gmail iOS / Android app | in-app browser or Chrome Custom Tab | usually empty or `android-app://com.google.android.gm` | Direct / dark |
| Real Google search result | direct | `https://www.google.com/` | Organic Search (correct) |

The leak exists because every common channel classifier — Adobe's natural-search
detection (Trulia today), GA4's search-engine list, and our Clickstream
"Marketing source" logic (which matches referrers against a `%google.com`-style
search-engine regex list) — treats *referrer = google.com + no UTM/gclid* as
Organic Search. Under the modern default referrer policy
(`strict-origin-when-cross-origin`) the interstitial's referrer is trimmed to just
`https://www.google.com/`, which is byte-identical to a real search click.

Three important corollaries:

1. **UTMs win.** If the email link carries `utm_*` params (or goes through an ESP
   click-tracking domain that appends them), the click is attributed to Email even
   when it passes through the Gmail redirector. The leak comes from **untagged
   links**: transactional emails, plain-text auto-linked URLs, links people paste
   into personal emails, and forwarded mail.
2. **It's not only Gmail.** The same `google.com/url` redirector is used for link
   clicks in Google Docs / Sheets / Slides / Chat / Calendar (`source=docs`, etc.).
   All of it lands as google.com referrals.
3. **Chrome hides its share in Direct.** The same click in Chrome shows up as
   Direct, so total email under-attribution is bigger than the organic leak alone.

---

## 2. Prove it in 30 minutes (manual test)

Host `referrer-probe.html` anywhere you can reach from email — an S3/static
bucket, an internal host, or GitHub Pages. (For end-to-end channel verification,
use a real trulia.com/hotpads.com URL instead — see step 4.)

1. Open the probe page, use the **link generator** at the top to produce three
   variants of a test URL:
   - `bare` — no parameters (this is the leaking case)
   - `utm` — `utm_source=gmail_test&utm_medium=email`
   - `canary` — a unique one-off param
2. Email all three links to yourself (Gmail account, and ideally one Outlook /
   Apple Mail account for comparison).
3. Click each link from every client/browser cell you care about:
   - Gmail web in **Chrome, Firefox, Safari, Edge**
   - Gmail **iOS app** and **Android app**
   - Apple Mail, Outlook (controls)
4. The probe records referrer + params + browser for each landing and shows the
   **channel verdict** our classifiers would produce. Export the log as CSV when
   the matrix is complete.

Expected result: the `bare` link clicked from Gmail web on Firefox/Safari/Edge
lands with a `google.com` referrer and verdict **"would be classified Organic
Search"**; the same click from Chrome lands with an empty referrer (**Direct**).

**End-to-end confirmation:** repeat the `bare`-link click against a real
trulia.com URL with a canary param (e.g. `?gmleak_test=<yourname>`), then find the
visit in Adobe Analytics (Trulia) or Amplitude/Clickstream (Zillow, HotPads) and
confirm the marketing channel it was assigned. That closes the loop from browser
behavior to the reported channel.

---

## 3. Size it at scale (SQL templates in `sql/`)

No single query isolates the leak perfectly (the referrer is usually identical to
real search), so use converging estimates:

| # | Method | File | What it gives you |
|---|---|---|---|
| 1 | **Redirector fingerprint** — referrers containing `google.com/url` (also `source=gmail` in the referrer query string). Only some browser/policy combos preserve the path, but where they do it is *proof*, and CDN/raw access logs keep the full `Referer` header even when the analytics layer only stores the domain. | `sql/01_redirector_fingerprint.sql` | A hard lower bound, and the browser mix of redirector traffic |
| 2 | **GSC deviation detection** — GSC clicks contain zero Gmail traffic, but beware the units: analytics counts *sessions*, GSC counts *clicks*, and sessions run structurally **lower** than clicks (multi-click visits collapse, blocked beacons, pre-beacon bounces). A raw "sessions > clicks" test never fires. What works: (a) pages with organic sessions but **zero GSC impressions** — unit-free, any such session is misattributed; (b) a **jump in a page's own session/click ratio** vs its trailing baseline, concentrated in non-Chrome on send days. | `sql/02_gsc_vs_organic_gap.sql` | Page-level anomaly detection, ongoing |
| 3 | **Email-send diff-in-diff** — for campaigns linking to specific URLs, measure google-organic sessions to those URLs in the hours after send vs baseline, split Chrome vs non-Chrome. The non-Chrome bump that Chrome doesn't show ≈ Gmail redirector leakage for that campaign. | `sql/03_email_send_diff_in_diff.sql` | A causal per-campaign estimate |
| 4 | **Chrome-anchor browser mix** — the leak only inflates non-Chrome Organic (Chrome's share lands in Direct), so Chrome organic sessions are a clean proxy for real search demand. Apply the baseline non-Chrome/Chrome mix (per page-type × device class) to Chrome sessions and read the non-Chrome excess as the leak. Sessions vs sessions, same source — no GSC unit mismatch. | `sql/04_chrome_anchor_browser_mix.sql` | The cleanest ongoing total-leak estimate |

Table/column names are placeholders — point them at the Trulia Adobe hit-level
tables or the Clickstream session tables (`session_marketing_info.utm_medium_nm`,
`referral_url`, etc.) as appropriate for the brand.

A quick standing metric once validated: **daily non-Chrome organic excess over
the Chrome-anchored expectation (method 4), plus zero-GSC-impression sessions
(method 2a)**. Trend both; email sends show up as non-Chrome spikes.

---

## 4. Shrink the leak (so what's left is measurable)

1. **Tag every link in every owned email** — including transactional and
   plain-text — with `utm_source/utm_medium` (or route through the ESP
   click-tracking domain). Tagged links are immune to the redirector because UTMs
   take priority over referrer in all of our classifiers.
2. After tagging, the residual google-referrer excess is forwarded/personal email
   plus Google Docs/Chat clicks — genuinely un-ownable, but now stable enough to
   subtract from SEO reporting.
3. Optionally maintain a **"Google redirector" channel rule** upstream of Organic
   Search for any referrer matching `google.\w+/url` so the provable share stops
   polluting SEO dashboards entirely.

## Caveats

- Browser behavior here is empirical, not contractual — Google changes the
  redirector and referrer policy over time. That's why step 2 (the probe) comes
  before trusting any historical assumption, and why it's worth re-running the
  matrix quarterly.
- Bot traffic also lands with google referrers; apply the standard `is_bot`
  filters before sizing.
- GSC clicks and analytics sessions are not 1:1 (sampling, consent loss,
  redirects); calibrate the GSC method on pages with negligible email exposure
  before reading the gap as "leak."
