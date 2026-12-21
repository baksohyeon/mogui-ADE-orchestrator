# dispatch matches a model rejection only in the last 8 pane lines

The rejected-model cleanup in `dispatch` matches the CLI's rejection wording only in the last 8 lines of the pane read, so an idle worker that quoted the phrase earlier is left running.
