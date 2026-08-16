-- Method 2: GSC-anchored deviation detection (NOT a level comparison)
--
-- UNITS WARNING — why a naive "sessions > GSC clicks" test never fires:
-- Adobe/Clickstream count SESSIONS (visits); GSC counts CLICKS at the SERP.
-- Sessions run structurally LOWER than clicks: multiple SERP clicks inside one
-- visit window collapse to one session, ad blockers eat the analytics beacon,
-- users bounce before the beacon fires, and redirects drop hits. Typical
-- session/click ratios sit well under 1.0, so Gmail leakage hides INSIDE the
-- deficit and never pushes sessions above clicks.
--
-- What still works, in order of reliability:
--   (a) ZERO-IMPRESSION PAGES — pages with google-organic sessions but ~0 GSC
--       impressions. Unit-free: Google never showed the page in search, so ANY
--       organic-attributed session there is misattributed. Strongest signal.
--   (b) RATIO DEVIATION — each page's daily session/click ratio vs that same
--       page's own trailing baseline. The level is meaningless; a JUMP in the
--       ratio (numerator grew without GSC clicks growing), especially on email
--       send days and in non-Chrome browsers, is the leak.
--
-- For a method with no GSC dependence at all, see 04_chrome_anchor_browser_mix.sql.
--
-- Inputs:
--   <ORGANIC_SESSIONS>: google-organic sessions (Adobe: Natural Search / google;
--     Clickstream: session_marketing_info.utm_medium_nm = 'organic' + google referrer)
--   <GSC_DAILY>: GSC URL-level export (page, date, clicks, impressions).
--     Normalize URLs the same way on both sides (strip params, trailing slash).

WITH organic AS (
  SELECT
    event_date,
    landing_page_url,
    CASE WHEN browser_family = 'Chrome' THEN 'chrome' ELSE 'non_chrome' END AS browser_bucket,
    COUNT(DISTINCT session_id) AS organic_sessions
  FROM <ORGANIC_SESSIONS>                       -- is_bot = false
  WHERE event_date BETWEEN '<START>' AND '<END>'
  GROUP BY 1, 2, 3
),

gsc AS (
  SELECT
    date AS event_date,
    page AS landing_page_url,
    SUM(clicks)      AS gsc_clicks,
    SUM(impressions) AS gsc_impressions
  FROM <GSC_DAILY>
  WHERE date BETWEEN '<START>' AND '<END>'
  GROUP BY 1, 2
),

joined AS (
  SELECT
    o.event_date,
    o.landing_page_url,
    o.browser_bucket,
    o.organic_sessions,
    COALESCE(g.gsc_clicks, 0)      AS gsc_clicks,
    COALESCE(g.gsc_impressions, 0) AS gsc_impressions
  FROM organic o
  LEFT JOIN gsc g
    ON o.event_date = g.event_date
   AND o.landing_page_url = g.landing_page_url
),

-- (b) each page's own trailing-28-day session/click ratio as its baseline
with_baseline AS (
  SELECT
    *,
    organic_sessions / NULLIF(gsc_clicks, 0) AS ratio,
    AVG(organic_sessions / NULLIF(gsc_clicks, 0)) OVER (
      PARTITION BY landing_page_url, browser_bucket
      ORDER BY event_date
      ROWS BETWEEN 28 PRECEDING AND 1 PRECEDING
    ) AS baseline_ratio
  FROM joined
  WHERE gsc_clicks > 0
)

-- (a) zero-impression sessions: pure misattribution, no calibration needed
SELECT 'zero_impression' AS signal,
       event_date, landing_page_url, browser_bucket,
       organic_sessions AS leaked_sessions_estimate
FROM joined
WHERE gsc_impressions = 0 AND organic_sessions > 0

UNION ALL

-- (b) ratio jumped above the page's own baseline: excess sessions estimate.
--     Expect this to fire in non_chrome on send days and stay quiet in chrome —
--     a jump in BOTH buckets means something else (rank change, GSC lag, PR).
SELECT 'ratio_deviation' AS signal,
       event_date, landing_page_url, browser_bucket,
       CAST(organic_sessions - baseline_ratio * gsc_clicks AS BIGINT) AS leaked_sessions_estimate
FROM with_baseline
WHERE baseline_ratio IS NOT NULL
  AND organic_sessions - baseline_ratio * gsc_clicks > <MIN_EXCESS>   -- noise floor, e.g. 20

ORDER BY leaked_sessions_estimate DESC;

-- Standing metric worth dashboarding:
--   daily SUM(leaked_sessions_estimate) by signal and browser_bucket.
--   Gmail signature = non_chrome-only spikes aligned with email sends.
-- Caveats: GSC lags ~2 days and samples URL-level data; exclude days where GSC
-- data is incomplete, and ignore pages Google dropped from the index mid-window
-- (their ratio explodes for reasons unrelated to email).
