-- Method 3: Email-send diff-in-diff (causal, per-campaign)
--
-- Pick campaigns whose emails link to specific URLs. Compare google-organic
-- sessions to those URLs in the hours after the send vs a baseline window,
-- split Chrome vs non-Chrome:
--
--   * non-Chrome bump with no matching Chrome bump  -> Gmail redirector leakage
--     (the Chrome share of the same clicks lands in Direct, not Organic)
--   * bump in BOTH -> something else (the email drove real searches, PR, etc.)
--
-- Inputs:
--   <ORGANIC_HITS>: hit- or session-level google-organic landings with timestamps
--   <CAMPAIGNS>:    one row per (campaign_id, send_ts, target_url) — from the ESP
--                   send log; only campaigns with UNTAGGED links are interesting
--                   (tagged links attribute to Email regardless of the redirector)

WITH sends AS (
  SELECT campaign_id, send_ts, target_url
  FROM <CAMPAIGNS>
  WHERE send_ts BETWEEN '<START>' AND '<END>'
),

windows AS (
  SELECT
    s.campaign_id,
    s.target_url,
    o.session_id,
    CASE WHEN o.browser_family = 'Chrome' THEN 'chrome' ELSE 'non_chrome' END AS browser_bucket,
    CASE
      WHEN o.landing_ts BETWEEN s.send_ts AND s.send_ts + INTERVAL 12 HOURS  THEN 'post'
      -- same clock window one week earlier controls for hour-of-day / day-of-week
      WHEN o.landing_ts BETWEEN s.send_ts - INTERVAL 7 DAYS
                            AND s.send_ts - INTERVAL 7 DAYS + INTERVAL 12 HOURS THEN 'baseline'
    END AS period
  FROM sends s
  JOIN <ORGANIC_HITS> o
    ON o.landing_page_url = s.target_url        -- normalize URLs consistently
   AND o.landing_ts BETWEEN s.send_ts - INTERVAL 7 DAYS AND s.send_ts + INTERVAL 12 HOURS
  WHERE o.is_bot = FALSE
)

SELECT
  campaign_id,
  target_url,
  browser_bucket,
  COUNT(DISTINCT CASE WHEN period = 'post'     THEN session_id END) AS post_sessions,
  COUNT(DISTINCT CASE WHEN period = 'baseline' THEN session_id END) AS baseline_sessions,
  COUNT(DISTINCT CASE WHEN period = 'post'     THEN session_id END)
    - COUNT(DISTINCT CASE WHEN period = 'baseline' THEN session_id END) AS lift
FROM windows
WHERE period IS NOT NULL
GROUP BY 1, 2, 3
ORDER BY campaign_id, browser_bucket;

-- Estimated Gmail->Organic leakage for the campaign:
--   SUM(lift) over non_chrome rows, floored at 0, minus any chrome lift
--   (chrome lift indicates a genuine-search confound and should be subtracted).
-- Divide by the campaign's delivered volume for a leak-per-1k-sends rate you can
-- apply to total email volume.
