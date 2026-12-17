---
title: "Plan: faster plant search"
status: ready for review
owner: juniper-api
---

# Plan: faster plant search

Search takes **840 ms** at the slow end, because every query scans the whole catalogue. Move it to a Postgres full-text index and keep the API the same.

## Steps

1. Add a generated `search_text` column with the name, common names and care tags.
2. Build the index without locking the table.
3. Send 10% of searches to it for a day and compare results.
4. Switch everyone over, then delete the old query.

## What could go wrong

| Risk | What we do |
| --- | --- |
| Misspelled names find nothing | Fall back to trigram matching |
| The index grows too large | 41 MB in staging, well under the limit |

```sql
create index concurrently plants_search_idx
  on plants using gin (search_text);
```
