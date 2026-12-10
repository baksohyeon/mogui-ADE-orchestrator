# Retire the event-driven wait wrapper

The event-driven wait wrapper is retired after a measured consuming read exited
successfully without printing the current message envelope. Live callers use
`scripts/inbox-monitor` for peek monitoring, `scripts/inbox-drain` for consuming
reads, or the direct bounded Orca check protocol.
