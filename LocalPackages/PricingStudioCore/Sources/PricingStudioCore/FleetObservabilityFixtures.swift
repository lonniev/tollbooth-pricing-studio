import Foundation

/// `service_status` payloads matching the Phase 1A telemetry contract,
/// plus preview fixtures for bleed / unsensed canvases.
public enum FleetObservabilityFixtures {
    /// Exact Phase 1A snapshot shape (`telemetry_version` 1, `enabled` true).
    public static let phase1ATelemetryJSON = """
    {
      "telemetry_version": 1,
      "telemetry": {
        "enabled": true,
        "otlp": false,
        "tools": {
          "calls": 12,
          "denied": 1,
          "sats_debited": 420,
          "duration": { "count": 12, "sum": 1.45 },
          "by_tool": {
            "weather_current": { "calls": 5, "denied": 0, "sats_debited": 200, "duration": { "count": 5, "sum": 0.62 } }
          }
        },
        "demand": {
          "weather_current": { "minute": 3, "hour": 42 }
        },
        "llm": {
          "input_tokens": 12000,
          "output_tokens": 1800,
          "duration": { "count": 4, "sum": 6.2 },
          "by_system": {
            "anthropic": { "input_tokens": 8000, "output_tokens": 1200, "duration": { "count": 3, "sum": 4.5 } },
            "openrouter": { "input_tokens": 4000, "output_tokens": 600, "duration": { "count": 1, "sum": 1.7 } }
          }
        },
        "http": {
          "hosts": {
            "api.anthropic.com": { "count": 3, "sum": 4.5 }
          }
        },
        "db": {
          "operations": 18,
          "duration": { "count": 18, "sum": 0.34 }
        },
        "jobs": {
          "runs": 2,
          "duration": { "count": 2, "sum": 14.2 }
        },
        "process": {
          "cpu_seconds": 0.42,
          "rss_bytes": 67108864,
          "start_time_unix": 1798117200.123,
          "uptime_seconds": 312.5
        }
      }
    }
    """

    public static let sensedOperatorJSON = """
    {
      "success": true,
      "slug": "goodearth",
      "version": "0.6.10",
      "tollbooth_dpyc_version": "0.141.0",
      "telemetry_version": 1,
      "telemetry": {
        "enabled": true,
        "otlp": false,
        "tools": {
          "calls": 1840,
          "denied": 12,
          "sats_debited": 2460,
          "duration": { "count": 1840, "sum": 220.4 },
          "by_tool": {
            "gdd_season_curve": { "calls": 410, "denied": 2, "sats_debited": 820, "duration": { "count": 410, "sum": 51.2 } }
          }
        },
        "demand": {
          "gdd_season_curve": { "minute": 8, "hour": 90 }
        },
        "llm": {
          "input_tokens": 90200,
          "output_tokens": 38200,
          "duration": { "count": 40, "sum": 62.0 },
          "by_system": {
            "openrouter": { "input_tokens": 90200, "output_tokens": 38200, "duration": { "count": 40, "sum": 62.0 } }
          }
        },
        "http": {
          "hosts": {
            "api.openai.com": { "count": 410, "sum": 48.0 },
            "api.neon.tech": { "count": 2200, "sum": 12.5 },
            "api.open-meteo.com": { "count": 960, "sum": 30.1 }
          }
        },
        "db": { "operations": 2200, "duration": { "count": 2200, "sum": 48.5 } },
        "jobs": { "runs": 6, "duration": { "count": 6, "sum": 18.0 } },
        "process": {
          "cpu_seconds": 64.0,
          "rss_bytes": 153092096,
          "start_time_unix": 1798032000.0,
          "uptime_seconds": 86400
        }
      }
    }
    """

    public static let bleedOperatorJSON = """
    {
      "success": true,
      "slug": "excalibur",
      "version": "0.9.2",
      "tollbooth_dpyc_version": "0.141.0",
      "telemetry_version": 1,
      "telemetry": {
        "enabled": true,
        "otlp": false,
        "tools": {
          "calls": 220,
          "denied": 4,
          "sats_debited": 180,
          "duration": { "count": 220, "sum": 40.0 },
          "by_tool": {}
        },
        "demand": {
          "post_tweet": { "minute": 1, "hour": 40 }
        },
        "llm": {
          "input_tokens": 48000,
          "output_tokens": 16000,
          "duration": { "count": 20, "sum": 30.0 },
          "by_system": {}
        },
        "http": {
          "hosts": {
            "api.x.com": { "count": 90, "sum": 22.0 },
            "api.openai.com": { "count": 70, "sum": 18.0 }
          }
        },
        "db": { "operations": 310, "duration": { "count": 310, "sum": 4.2 } },
        "jobs": { "runs": 1, "duration": { "count": 1, "sum": 2.0 } },
        "process": {
          "cpu_seconds": 12.0,
          "rss_bytes": 197132288,
          "start_time_unix": 1798070000.0,
          "uptime_seconds": 43000
        }
      }
    }
    """

    public static let unsensedOperatorJSON = """
    {
      "success": true,
      "service": "schwab-mcp",
      "slug": "schwab",
      "version": "0.4.1",
      "tollbooth_dpyc_version": "0.140.0",
      "vault_configured": true
    }
    """

    public static let telemetryDisabledJSON = """
    {
      "success": true,
      "slug": "sample",
      "version": "1.0.0",
      "tollbooth_dpyc_version": "0.141.0",
      "telemetry_version": 1,
      "telemetry": {
        "enabled": false,
        "otlp": false,
        "tools": {
          "calls": 0,
          "denied": 0,
          "sats_debited": 0,
          "duration": { "count": 0, "sum": 0.0 },
          "by_tool": {}
        },
        "demand": {},
        "llm": {
          "input_tokens": 0,
          "output_tokens": 0,
          "duration": { "count": 0, "sum": 0.0 },
          "by_system": {}
        },
        "http": { "hosts": {} },
        "db": { "operations": 0, "duration": { "count": 0, "sum": 0.0 } },
        "jobs": { "runs": 0, "duration": { "count": 0, "sum": 0.0 } },
        "process": {
          "cpu_seconds": 0.1,
          "rss_bytes": 32000000,
          "start_time_unix": 1798117200.0,
          "uptime_seconds": 10
        }
      }
    }
    """

    public static let telemetryNullJSON = """
    {
      "success": true,
      "slug": "sample",
      "version": "1.0.0",
      "tollbooth_dpyc_version": "0.141.0",
      "telemetry_version": 1,
      "telemetry": null
    }
    """

    public static func sensedVitals(nodeId: String = "npub1sample0operator0000000000000000000000000000000000000000000") -> NodeVitals {
        NodeVitalsDecoder.decode(
            data: Data(sensedOperatorJSON.utf8),
            nodeId: nodeId,
            fetchedAt: Date(timeIntervalSince1970: 1_798_113_600)
        )
    }

    public static func bleedVitals(nodeId: String = "npub1bleed0operator000000000000000000000000000000000000000000") -> NodeVitals {
        // Preview bleed: Phase 1A has no vendor-billed sats, so the canvas
        // fixture overlays a shortfall the Money lens can show.
        var vitals = NodeVitalsDecoder.decode(
            data: Data(bleedOperatorJSON.utf8),
            nodeId: nodeId,
            fetchedAt: Date(timeIntervalSince1970: 1_798_113_600)
        )
        vitals.burnSatsPerDay = 720
        vitals.idleFloorSatsPerDay = 90
        vitals.patronRevenueSatsPerDay = 180
        vitals.vendors = [
            VendorBill(host: "api.x.com", name: "X", calls: 90, costSats: 400, durationSeconds: 22),
            VendorBill(host: "api.openai.com", name: "OpenAI", calls: 70, costSats: 260, durationSeconds: 18)
        ]
        return vitals
    }

    public static func unsensedVitals(nodeId: String = "npub1unsensedoperator00000000000000000000000000000000000000") -> NodeVitals {
        NodeVitalsDecoder.decode(
            data: Data(unsensedOperatorJSON.utf8),
            nodeId: nodeId,
            fetchedAt: Date(timeIntervalSince1970: 1_798_113_600)
        )
    }

    /// Round-robin sensed / bleed / unsensed fixtures for example canvases.
    /// Available in Release so TestFlight can show Phase 1C before wheels
    /// publish live telemetry.
    public static func sampleVitalsByNpub(nodeIds: [String]) -> [String: NodeVitals] {
        var map: [String: NodeVitals] = [:]
        for (index, nodeId) in nodeIds.enumerated() {
            switch index % 3 {
            case 0:
                map[nodeId] = sensedVitals(nodeId: nodeId)
            case 1:
                map[nodeId] = bleedVitals(nodeId: nodeId)
            default:
                map[nodeId] = unsensedVitals(nodeId: nodeId)
            }
        }
        if map.isEmpty {
            let fallback = sensedVitals()
            map[fallback.nodeId] = fallback
        }
        return map
    }
}
