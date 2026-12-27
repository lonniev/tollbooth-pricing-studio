- Network Topology draws Layer 1 uses edges from `llm.by_system` as well as
  `http.hosts`. An operator whose telemetry names OpenRouter now attaches to
  `vendor:openrouter` even when the HTTP host map is empty, and a declared
  zero-count `openrouter.ai` host is enough to show the edge before the
  current process has called the model router.
