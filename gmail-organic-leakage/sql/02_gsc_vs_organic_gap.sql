-- Method 2: Google Search Console triangulation (upper-bound, ongoing metric)
--
-- GSC clicks are counted by Google at the SERP, so they contain ZERO Gmail
-- traffic. If our analytics reports google-organic sessions to a landing page
-- far in excess of GSC clicks for that page/day — and especially if the page has
-- ~0 GSC impressions — the excess is misattributed (Gmail redirector, Docs, bots).
-- The Gmail signature: the excess concentrates in NON-Chrome browsers and spikes
-- on email-send days (Chrome's share of the same clicks hides in Direct).
--
-- Inputs:
--   <ORGANIC_SESSIONS>: sessions attributed to google organic
--     (Clickstream: session_marketing_info.utm_medium_nm = 'organic' + google
--      referrer; Adobe/Trulia: marketing channel = Natural Search, engine google)
--   <GSC_DAILY>: GSC URL-level export (page, date, clicks, impressions)
--
-- Calibrate first: on pages with negligible email exposure, sessions/gsc_clicks
-- lands near a stable ratio R (tracking loss, redirects, consent). Read
-- excess = sessions - R * gsc_clicks, not the raw difference.

WITH organic AS (
  SELECT
    event_date,
    landing_page_url,
    CASE WHEN browser_family = 'Chrome' THEN 'chrome' ELSE 'non_chrome' END AS browser_bucket,
    COUNT(DISTINCT session_id) AS organic_sessions
  FROM <ORGANIC_SESSIONS>                       -- google-organic sessions, is_bot = false
  WHERE event_date BETWEEN '<START>' AND '<END>'
  GROUP BY 1, 2, 3
),

gsc AS (
  SELECT
    date       AS event_date,
    page       AS landing_page_url,             -- normalize: strip params, trailing slash to match
    SUM(clicks)      AS gsc_clicks,
    SUM(impressions) AS gsc_impressions
  FROM <GSC_DAILY>
  WHERE date BETWEEN '<START>' AND '<END>'
  GROUP BY 1, 2
)

SELECT
  o.event_date,
  o.landing_page_url,
  o.browser_bucket,
  o.organic_sessions,
  COALESCE(g.gsc_clicks, 0)      AS gsc_clicks,
  COALESCE(g.gsc_impressions, 0) AS gsc_impressions,
  -- Sessions to pages Google never showed in search = pure misattribution
  CASE WHEN COALESCE(g.gsc_impressions, 0) = 0 THEN o.organic_sessions ELSE 0 END AS zero_impression_sessions,
  o.organic_sessions - <R> * COALESCE(g.gsc_clicks, 0) AS excess_vs_calibrated   -- set <R> from calibration
FROM organic o
LEFT JOIN gsc g
  ON o.event_date = g.event_date
 AND o.landing_page_url = g.landing_page_url
ORDER BY excess_vs_calibrated DESC;

-- Standing metric worth dashboarding:
--   daily SUM(zero_impression_sessions) split by browser_bucket.
--   Email sends show up as non_chrome spikes; a flat chrome line confirms the
--   Gmail mechanism rather than a GSC data gap.
