# fd lifecycle

The probe loader verifies both sides of the ownership rule:

- failure before start and duplicate attachment leave the descriptor open for
  the caller;
- successful attachment transfers a duplicate to Go;
- packet input is classified;
- synchronous stop wakes the blocking poll and closes only the transferred
  duplicate, leaving the caller's original descriptor open.
