-- Method 4: Chrome-anchor browser-mix estimate (no GSC, no unit mismatch)
--
-- Key asymmetry: the Gmail redirector only inflates Organic in NON-Chrome
-- browsers. In Chrome, Gmail suppresses the referrer and the click lands in
-- Direct. So Chrome google-organic sessions are an (almost) clean measure of
-- real search demand, and the site's normal browser mix converts them into an
-- expected non-Chrome count. Everything above expectation is the leak:
--
--   expected_non_chrome = chrome_sessions * MIX          (MIX = non_chrome/chrome
--                                                          ratio from baseline)
--   leaked_sessions     = actual_non_chrome - expected_non_chrome
--
-- Everything stays in SESSIONS, same analytics source, so the Adobe-sessions-
-- vs-GSC-clicks unit problem from method 2 does not exist here.
--
-- Calibrating MIX: compute it from google-organic sessions on page-days with
-- minimal email exposure — e.g. pages never linked in emails, or hours far from
-- any send. Compute it per page-type (SRP vs PDP vs content) and per device
-- class: browser mix differs sharply between desktop and mobile, so never mix
-- them in one ratio. Recalibrate monthly; browser share drifts.

WITH organic AS (
  SELECT
    event_date,
    landing_page_url,
    page_type,                                   -- SRP / PDP / content / other
    device_class,                                -- desktop / mobile / tablet
    COUNT(DISTINCT CASE WHEN browser_family =  'Chrome' THEN session_id END) AS chrome_sessions,
    COUNT(DISTINCT CASE WHEN browser_family <> 'Chrome' THEN session_id END) AS non_chrome_sessions
  FROM <ORGANIC_SESSIONS>                        -- google-organic, is_bot = false
  WHERE event_date BETWEEN '<START>' AND '<END>'
  GROUP BY 1, 2, 3, 4
),

-- baseline mix from clean segments (swap in your own clean-segment definition)
mix AS (
  SELECT
    page_type,
    device_class,
    SUM(non_chrome_sessions) / NULLIF(SUM(chrome_sessions), 0) AS baseline_mix
  FROM organic
  WHERE landing_page_url NOT IN (SELECT target_url FROM <EMAIL_LINKED_URLS>)
  GROUP BY 1, 2
)

SELECT
  o.event_date,
  o.page_type,
  o.device_class,
  o.landing_page_url,
  o.chrome_sessions,
  o.non_chrome_sessions,
  CAST(o.chrome_sessions * m.baseline_mix AS BIGINT)          AS expected_non_chrome,
  CAST(o.non_chrome_sessions - o.chrome_sessions * m.baseline_mix AS BIGINT) AS leaked_sessions_estimate
FROM organic o
JOIN mix m
  ON o.page_type = m.page_type AND o.device_class = m.device_class
WHERE o.non_chrome_sessions - o.chrome_sessions * m.baseline_mix > <MIN_EXCESS>  -- noise floor
ORDER BY leaked_sessions_estimate DESC;

-- Reading the result:
--   * SUM(leaked_sessions_estimate) per day = the ongoing "Gmail -> Organic"
--     tracker. Expect spikes aligned with email sends; a quiet Chrome column is
--     the confirmation the excess is redirector traffic, not real demand.
--   * This also catches Google Docs/Chat redirector clicks (same mechanism).
-- Caveats:
--   * Small chrome_sessions counts make the expectation unstable — aggregate to
--     page_type or weekly granularity before trusting page-level numbers.
--   * A browser-specific ranking or UX change (e.g. Safari-only rendering bug)
--     shifts mix for non-Gmail reasons; the send-time correlation from
--     03_email_send_diff_in_diff.sql is the disambiguator.
