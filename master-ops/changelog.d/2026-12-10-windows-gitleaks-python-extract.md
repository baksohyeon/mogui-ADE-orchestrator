# Extract the Windows gitleaks archive with Python

The template CI Windows leg extracts `gitleaks.pkg` with the Python interpreter
installed by `actions/setup-python`, so it continues to work on runner images
that do not include the Git Bash `unzip` command.
