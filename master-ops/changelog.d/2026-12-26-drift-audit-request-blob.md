# Model drift checks skip request-body copies

`model-drift-audit` and `model-identity-probe` no longer count `api-request-blob` and `api-request-shape` events as assistant turns. Those events copy earlier assistant messages without a model, so a single-model session was reported as drifting with `<missing>` turns. Real assistant turns with no model still count as `<missing>`.
