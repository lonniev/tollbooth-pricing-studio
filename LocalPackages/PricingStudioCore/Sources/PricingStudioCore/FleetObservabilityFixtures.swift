import Foundation

/// Realistic `service_status` payloads for previews and fixture tests,
/// usable before Phase 1B wheels publish live telemetry.
public enum FleetObservabilityFixtures {
    public static let sensedOperatorJSON = """
    {
      "success": true,
      "slug": "goodearth",
      "version": "0.6.10",
      "tollbooth_dpyc_version": "0.141.0",
      "telemetry_version": 1,
      "telemetry": {
        "telemetry_version": 1,
        "sampled_at": "2026-12-24T12:00:00Z",
        "tools": { "calls": 1840, "sats": 2460, "demand": 0.72 },
        "llm": { "tokens": 128400, "prompt_tokens": 90200, "completion_tokens": 38200 },
        "upstream": [
          { "host": "api.openai.com", "name": "OpenAI", "calls": 410, "cost_sats": 820 },
          { "host": "api.neon.tech", "name": "Neon", "calls": 2200, "cost_sats": 140 },
          { "host": "api.open-meteo.com", "name": "Open-Meteo", "calls": 960, "cost_sats": 0 }
        ],
        "neon": { "queries": 2200, "compute_seconds": 48.5 },
        "process": { "rss_mb": 146, "cpu_pct": 7.4, "uptime_s": 86400 },
        "cost": {
          "burn_sats_per_day": 1100,
          "idle_floor_sats_per_day": 140,
          "patron_revenue_sats_per_day": 2460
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
        "telemetry_version": 1,
        "tools": { "calls": 220, "sats": 180, "demand": 0.31 },
        "llm": { "tokens": 64000 },
        "upstream": [
          { "host": "api.x.com", "name": "X", "calls": 90, "cost_sats": 400 },
          { "host": "api.openai.com", "name": "OpenAI", "calls": 70, "cost_sats": 260 }
        ],
        "neon": { "queries": 310 },
        "process": { "rss_mb": 188, "cpu_pct": 11.0, "uptime_s": 43000 },
        "cost": {
          "burn_sats_per_day": 720,
          "idle_floor_sats_per_day": 90,
          "patron_revenue_sats_per_day": 180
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

    public static func sensedVitals(nodeId: String = "npub1sample0operator0000000000000000000000000000000000000000000") -> NodeVitals {
        NodeVitalsDecoder.decode(
            data: Data(sensedOperatorJSON.utf8),
            nodeId: nodeId,
            fetchedAt: Date(timeIntervalSince1970: 1_798_113_600)
        )
    }

    public static func bleedVitals(nodeId: String = "npub1bleed0operator000000000000000000000000000000000000000000") -> NodeVitals {
        NodeVitalsDecoder.decode(
            data: Data(bleedOperatorJSON.utf8),
            nodeId: nodeId,
            fetchedAt: Date(timeIntervalSince1970: 1_798_113_600)
        )
    }

    public static func unsensedVitals(nodeId: String = "npub1unsensedoperator00000000000000000000000000000000000000") -> NodeVitals {
        NodeVitalsDecoder.decode(
            data: Data(unsensedOperatorJSON.utf8),
            nodeId: nodeId,
            fetchedAt: Date(timeIntervalSince1970: 1_798_113_600)
        )
    }
}
