# master-succeed boot keeps the predecessor's child jobs

Before it closes the predecessor pane, `master-succeed boot` lists the predecessor's descendant jobs (shell children and everything under them; MCP servers and tool helpers are left out). If any run it stops with exit 47, names each pid and command, and closes nothing. `--allow-child-jobs` closes anyway and prints the list.
