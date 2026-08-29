-- Method 1: Google-redirector fingerprint (hard lower bound)
--
-- Gmail (and Google Docs/Chat) clicks route through https://www.google.com/url?...
-- In browser/policy combos where the referrer path survives, the referrer on our
-- side literally contains "google.com/url" (often with source=gmail in its query
-- string). A real search click never has that path.
--
-- Where to run:
--   * Best source: CDN / raw access logs, which keep the full Referer header.
--   * Clickstream: swap in the session table and full-referrer column
--     (e.g. referral_url on the first hit of the session).
--   * Trulia (Adobe): the hit-level referrer column on the first hit.
--
-- Replace <SESSIONS>, column names, and the date range before running.

WITH landings AS (
  SELECT
    session_id,
    event_date,
    browser_family,                          -- e.g. Chrome / Safari / Firefox / Edge
    landing_page_url,
    referral_url                             -- FULL referrer, not just the domain
  FROM <SESSIONS>                            -- e.g. clickstream session table, is_bot = false
  WHERE event_date BETWEEN '<START>' AND '<END>'
)

SELECT
  event_date,
  browser_family,
  CASE
    WHEN referral_url RLIKE 'google\\.[a-z.]+/url'        THEN 'google_redirector'   -- proof: Gmail/Docs
    WHEN referral_url RLIKE '^https?://([a-z0-9-]+\\.)*google\\.' THEN 'google_plain' -- search OR trimmed redirector
    ELSE 'other'
  END AS referrer_class,
  COUNT(DISTINCT session_id)  AS sessions,
  COUNT(DISTINCT CASE WHEN referral_url LIKE '%source=gmail%' THEN session_id END) AS gmail_flagged_sessions
FROM landings
WHERE referral_url RLIKE 'google\\.'
GROUP BY 1, 2, 3
ORDER BY 1, 2, 3;

-- Reading the result:
--   * google_redirector sessions are definitively NOT search. Their browser mix
--     tells you which browsers preserve the path.
--   * For browsers where the path never survives (most), this undercounts to ~0;
--     use methods 2 and 3 for those.
