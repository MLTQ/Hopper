# Cutting room

Renders the persisted cut queue across visible owners with active jobs first. Rows show episode, owner and actual worker status. Show navigation, cancellation and retry use the existing delegated podcast actions. Feed text and status messages remain escaped.

For locally owned jobs with saved analysis, **Inspect & edit** opens the interactive Edit desk modal (`inspectJobDialog`): a visual timeline bar (positioned via DOM style properties to satisfy strict `style-src 'self'` CSP), per-segment confidence/reason inspection, original-audio splice preview, and checkboxes to restore individual segments and re-render locally without re-running the LLM agent.
