# Memory curator migration safeguards

- Migration rejects reserved Beads metadata names before writing bodies or ownership.
- Migrated L1 bodies retain their source Beads value for ownership recovery, and invalid-body diagnostics escape paths and parse errors.
