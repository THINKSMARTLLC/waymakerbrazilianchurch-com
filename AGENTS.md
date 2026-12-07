# Database changes

- Apply schema changes through the Lovable Database migration tool and preserve its generated Drizzle journal and snapshots; this keeps deployed changes and repository history aligned.
- Keep database access regression tests in `tests/*.sql` and execute them using a privileged connection with client-role switching against existing records; this verifies real row permissions without modifying user data.