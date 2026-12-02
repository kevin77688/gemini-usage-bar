import Foundation

/// Responses captured from gemini.google.com on 2026-12-02 (build boq_gemini-web-uiserver_20261201.10),
/// sanitized: upsell copy shortened, no personal data. Values are real.
enum GeminiFixtures {
    /// `executeQuery` with the CURRENT signature (`includeUsageLimits: true`), signed in, Google AI Pro.
    /// Main result first, then `__defer__` chunks. No XSSI prefix (as observed).
    static let currentQuerySignedIn = #"""
    [{
      "data": {
        "viewer": {
          "if_extra_usage_enabled": {
            "__typename": "Viewer",
            "rpcs": {
              "getUsageInfo": {
                "advancedSettings": null,
                "pools": [
                  {"poolType": "GXU_WEEKLY", "remainingCredits": "47965"},
                  {"poolType": "GXU_FIVE_HOURLY", "remainingCredits": "2400"}
                ],
                "useOverageAiCredits": false
              },
              "id": "ViewerRpcs__viewer_rpcs_v1"
            }
          },
          "rpcs": {
            "getUsageInfo": {
              "advancedSettings": null,
              "pools": [
                {"gxu": {"windowRefreshesAt": "2026-12-08T03:02:56.993843Z"}, "percentageUsed": 0.00864372, "poolType": "GXU_WEEKLY"},
                {"gxu": {"windowRefreshesAt": "2026-12-02T10:02:56.993639Z"}, "percentageUsed": 0, "poolType": "GXU_FIVE_HOURLY"}
              ],
              "subscriptionTier": "TIER1",
              "useOverageAiCredits": false
            },
            "id": "ViewerRpcs__viewer_rpcs_v1"
          },
          "status": {
            "accountAttributes": {
              "isDasherAccount": false,
              "isTier1ConsumerAccount": true,
              "isTier2ConsumerAccount": false,
              "isTierNeonConsumerAccount": false
            },
            "featureGates": {
              "canManageSubscriptionsInSettings": true,
              "canSeeEnterpriseBusinessUi": false,
              "canSeeHeliumToTier1Upsell": false,
              "canSeePaidAeConsumerTos": false,
              "canSeeTierHeliumLogo": false,
              "canSeeTierNeonLogo": false,
              "canSeeUsageLimits": true,
              "canUpgradeToTier1Subscription": false,
              "canUpgradeToTier2Subscription": true,
              "canUpgradeToTierHeliumSubscription": false,
              "canUseTier2Quota": false,
              "canViewSubscriptionsInSettings": false
            }
          }
        }
      },
      "path": []
    },
    {
      "data": {
        "__typename": "Viewer",
        "if_workspace_upsell_enabled": {
          "rpcs": {
            "fetchRecommendations": {
              "recommendationsForSurfaceResponses": [
                {"recommendationSurface": {"rpOnramp": "GEMINI_CHAT_USAGE_LIMITS_UPSELL"}, "recommendations": []}
              ]
            },
            "id": "ViewerRpcs__viewer_rpcs_v1"
          }
        }
      },
      "path": ["viewer", "__defer__:4:UsagePage_usageLimitsViewer$defer$UsageUpgradeBanner_viewer"]
    },
    {
      "data": {
        "__typename": "ViewerRpcs",
        "getG1Interventions": {
          "interventionEntries": [
            {"intervention": {"interventionButton": null}, "onrampContext": {"geminiManagePlanButton": null, "geminiSettingsUpgradeButton": null}}
          ]
        }
      },
      "path": ["viewer", "rpcs", "__defer__:0:UsagePage_g1Viewer$defer$UsageHeader_g1Rpcs"]
    },
    {
      "data": {
        "__typename": "ViewerRpcs",
        "getG1Interventions": {
          "interventionEntries": [
            {
              "intervention": {
                "advancedCard": {
                  "description": null,
                  "image": null,
                  "multiItemSubline": {"primaryTextItem": null, "secondaryTextItem": {"htmlText": {"privateDoNotAccessOrElseSafeHtmlWrappedValue": "$19.99/month"}, "markdownText": null}},
                  "title": {"htmlText": {"privateDoNotAccessOrElseSafeHtmlWrappedValue": "Get 5x more usage with AI Ultra"}, "markdownText": null}
                }
              },
              "onrampContext": {"geminiUsageSettingsUpgradeBanner": {"__typename": "google_internal_subscriptions_firstparty_v1_OnrampContext_GeminiUsageSettingsUpgradeBanner"}}
            }
          ]
        }
      },
      "path": ["viewer", "rpcs", "__defer__:1:UsagePage_g1Viewer$defer$UsageUpgradeBanner_g1Rpcs"]
    }]
    """#

    /// Same query with the XSSI prefix some Google endpoints add, mid-window usage, Ultra tier,
    /// extra usage switched on. Synthetic variant of the real shape.
    static let currentQueryWithXSSIPrefix = #"""
    )]}'
    [{"data":{"viewer":{"if_extra_usage_enabled":{"__typename":"Viewer","rpcs":{"getUsageInfo":{"advancedSettings":null,"pools":[{"poolType":"GXU_FIVE_HOURLY","remainingCredits":"1392"},{"poolType":"GXU_WEEKLY","remainingCredits":"39674"}],"useOverageAiCredits":true},"id":"ViewerRpcs__viewer_rpcs_v1"}},"rpcs":{"getUsageInfo":{"advancedSettings":null,"pools":[{"gxu":{"windowRefreshesAt":"2026-12-02T12:15:00Z"},"percentageUsed":0.42,"poolType":"GXU_FIVE_HOURLY"},{"gxu":{"windowRefreshesAt":"2026-12-07T09:00:00.5Z"},"percentageUsed":0.18,"poolType":"GXU_WEEKLY"}],"subscriptionTier":"TIER2","useOverageAiCredits":true},"id":"ViewerRpcs__viewer_rpcs_v1"},"status":{"accountAttributes":{"isDasherAccount":false,"isTier1ConsumerAccount":false,"isTier2ConsumerAccount":true,"isTierNeonConsumerAccount":false},"featureGates":{"canSeeUsageLimits":true}}}},"path":[]}]
    """#

    /// `executeQuery` with the LEGACY signature (CodexBar's), signed in. Note the extra-usage pools
    /// carry `pool: "gxu"` instead of `poolType` (order matches the main pools).
    static let legacyQuerySignedIn = #"""
    [{"data":{"viewer":{"if_extra_usage_enabled":{"__typename":"Viewer","rpcs":{"getG1Interventions":{"interventionEntries":[]},"getUsageInfo":{"advancedSettings":null,"pools":[{"pool":"gxu","remainingCredits":"47965"},{"pool":"gxu","remainingCredits":"2400"}],"useOverageAiCredits":false},"id":"ViewerRpcs__viewer_rpcs_v1"}},"if_workspace_upsell_enabled":{"rpcs":{"fetchRecommendations":null,"id":"ViewerRpcs__viewer_rpcs_v1"}},"rpcs":{"getG1Interventions":{"interventionEntries":[]},"getUsageInfo":{"advancedSettings":null,"pools":[{"gxu":{"windowRefreshesAt":"2026-12-08T03:02:56.993843Z"},"percentageUsed":0.00864372,"poolType":"GXU_WEEKLY"},{"gxu":{"windowRefreshesAt":"2026-12-02T10:02:56.993639Z"},"percentageUsed":0,"poolType":"GXU_FIVE_HOURLY"}],"subscriptionTier":"TIER1","useOverageAiCredits":false},"getUserStatus":{"featureGates":["CAN_ENROLL_IN_AUREUS"]},"id":"ViewerRpcs__viewer_rpcs_v1"}}},"errors":[{"errorType":"DATA_FETCHING_EXCEPTION","extensions":{"status":{"code":3,"message":"Request contains an invalid argument."}},"message":"Request contains an invalid argument.","path":["viewer","if_workspace_upsell_enabled","rpcs","fetchRecommendations"]}],"path":[]}]
    """#

    /// Legacy signature, NO cookies (captured with curl): HTTP 200, getUsageInfo null + permission errors.
    static let legacyQueryAnonymous = #"""
    [{
      "data": {
        "viewer": {
          "rpcs": {
            "getUserStatus": {"featureGates": ["CAN_ENROLL_IN_AUREUS"]},
            "getUsageInfo": null,
            "id": "ViewerRpcs__viewer_rpcs_v1",
            "getG1Interventions": null
          },
          "if_extra_usage_enabled": {
            "__typename": "Viewer",
            "rpcs": {"getG1Interventions": null, "getUsageInfo": null, "id": "ViewerRpcs__viewer_rpcs_v1"}
          },
          "if_workspace_upsell_enabled": {
            "rpcs": {"fetchRecommendations": null, "id": "ViewerRpcs__viewer_rpcs_v1"}
          }
        }
      },
      "errors": [{
        "message": "The caller does not have permission",
        "errorType": "DATA_FETCHING_EXCEPTION",
        "path": ["viewer", "rpcs", "getUsageInfo"],
        "extensions": {"status": {"code": 7, "message": "The caller does not have permission"}}
      }, {
        "message": "Request is missing required authentication credential. Expected OAuth 2 access token, login cookie or other valid authentication credential.",
        "errorType": "DATA_FETCHING_EXCEPTION",
        "path": ["viewer", "if_workspace_upsell_enabled", "rpcs", "fetchRecommendations"],
        "extensions": {"status": {"code": 16, "message": "Request is missing required authentication credential.", "details": [{"@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "UNAUTHENTICATED", "domain": "assistant.boq.bard.application.BardErrorCode", "metadata": {"bard_error_code": "1016"}}]}}
      }],
      "path": []
    }]
    """#

    /// Older shape seen by CodexBar: viewer null when signed out.
    static let viewerNull = #"[{"data":{"viewer":null}}]"#

    /// Empty pools (account without usage windows).
    static let emptyPools = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":{"subscriptionTier":"TIER1","pools":[],"useOverageAiCredits":false}}}},"path":[]}]"#

    /// A retired / unknown query_signature returns HTTP 404 with Google's HTML error page.
    static let notFoundHTML = #"<html lang="en" dir=ltr><meta charset=utf-8><meta name=viewport content="initial-scale=1, minimum-scale=1, width=device-width"><title>Error 404 (Not Found)!!1</title><p><b>404.</b> <ins>That’s an error.</ins><p>The requested URL was not found on this server.  <ins>That’s all we know.</ins>"#

    /// Trimmed /usage page HTML. The preload block format is real (2026-12-02):
    /// `<script type="application/json" data-bg3-relay-preload nonce=…>{"events":[{"id":"usage:0","kind":"chunk","chunk":"<JSON string>"}]}</script>`
    static let usagePageHTML = #"""
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Usage</title>
    <script nonce="n0nce">window.WIZ_global_data = {"cfb2h":"boq_gemini-web-uiserver_20261201.10_p0","nVwyhb":false,"oPEP7c":"someone@example.com","SNlM0e":"AFakeXsrfToken:1764660000000"};</script>
    </head><body><c-wiz><main>Usage limits</main></c-wiz>
    <script type="application/json" data-bg3-relay-preload nonce="n0nce">{"events":[{"id":"usage:0","kind":"chunk","chunk":"[{\"data\":{\"viewer\":{\"status\":{\"featureGates\":{\"canSeeUsageLimits\":true,\"canManageSubscriptionsInSettings\":true,\"canSeeEnterpriseBusinessUi\":false,\"canSeeHeliumToTier1Upsell\":false,\"canSeePaidAeConsumerTos\":false,\"canSeeTierHeliumLogo\":false,\"canSeeTierNeonLogo\":false,\"canUpgradeToTier1Subscription\":false,\"canUpgradeToTier2Subscription\":true,\"canUpgradeToTierHeliumSubscription\":false,\"canUseTier2Quota\":false,\"canViewSubscriptionsInSettings\":false},\"accountAttributes\":{\"isDasherAccount\":false,\"isTier1ConsumerAccount\":true,\"isTier2ConsumerAccount\":false,\"isTierNeonConsumerAccount\":false}},\"rpcs\":{\"id\":\"ViewerRpcs__viewer_rpcs_v1\",\"getUsageInfo\":{\"subscriptionTier\":\"TIER1\",\"pools\":[{\"poolType\":\"GXU_WEEKLY\",\"percentageUsed\":0.00864372,\"gxu\":{\"windowRefreshesAt\":\"2026-12-08T03:02:56.993843Z\"}},{\"poolType\":\"GXU_FIVE_HOURLY\",\"percentageUsed\":0.0,\"gxu\":{\"windowRefreshesAt\":\"2026-12-02T10:02:56.993639Z\"}}],\"advancedSettings\":null,\"useOverageAiCredits\":false}},\"if_extra_usage_enabled\":{\"__typename\":\"Viewer\",\"rpcs\":{\"id\":\"ViewerRpcs__viewer_rpcs_v1\",\"getUsageInfo\":{\"pools\":[{\"poolType\":\"GXU_WEEKLY\",\"remainingCredits\":\"47965\"},{\"poolType\":\"GXU_FIVE_HOURLY\",\"remainingCredits\":\"2400\"}],\"advancedSettings\":null,\"useOverageAiCredits\":false}}}}},\"path\":[]}]"}]}</script>
    </body></html>
    """#

    /// What /usage looks like without a session: no preload block, sign-in links.
    static let signedOutUsagePageHTML = #"""
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Gemini</title>
    <script nonce="n0nce">window.WIZ_global_data = {"cfb2h":"boq_gemini-web-uiserver_20261201.10_p0","nVwyhb":false};</script>
    </head><body><a href="https://accounts.google.com/ServiceLogin?passive=1209600&amp;continue=https://gemini.google.com/usage">Sign in</a></body></html>
    """#

    /// accounts.google.com sign-in page (what a redirect lands on).
    static let googleSignInPageHTML = #"""
    <!doctype html><html lang="en"><head><title>Gemini - sign in - Google Accounts</title></head><body><form action="https://accounts.google.com/v3/signin/identifier" method="post"><input type="email" name="identifier"></form></body></html>
    """#
}
