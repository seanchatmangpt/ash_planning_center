# code-alignment — ash_planning_center v26.11.17

Standing: PASS

## Identity
- Path: `/Users/sac/ash_planning_center`
- Branch at generation: main
- HEAD: ebc3a24ba8e5f7fff4ed107b7a58ef99c9d9df01
- Tracked files: 28
- Tracked docs markdown: 6

## Build manifests (tracked at the commit above)
- `mix.exs`
- `README.md`

## Top-level layout (tracked file counts)
- `.`: 6
- `.github`: 1
- `config`: 1
- `docs`: 6
- `lib`: 8
- `priv`: 3
- `test`: 3

## Prior doc waves
- `docs/jira/v26.9.19`
- `docs/jira/v26.11.12`
- `docs/jira/v26.11.16`

## Falsifiers
- Any tracked path above absent at HEAD, or a count differing from `git ls-files`.
- HEAD sha not equal to or an ancestor of the live HEAD.

## Acceptance
```bash
python3 ~/zcode-cli/scripts/docs_v261117.py validate /Users/sac/ash_planning_center
```
Expected: exit 0 and `PASS`.

## See Also
- `~/zcode-cli/scripts/docs_v261117.py`
