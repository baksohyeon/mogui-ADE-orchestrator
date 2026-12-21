# master-succeed boot watches every transcript of the seat

A line that does not parse after the last conversational record of a Claude predecessor's transcript now counts as unfinished, so a FIN before it is not accepted. On a transcript FIN, a write to any `*.jsonl` of the seat changed since the request, subagent files included, restarts the quiet window.
