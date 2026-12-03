# Specification System — luci-app-microsocks

This document defines the format, rules, and procedures for creating and maintaining project specifications. It is the source of truth for how specs are structured.

## Purpose

Specifications provide AI coding agents with deterministic context about system behavior, interfaces, and architectural decisions. They enable agents to make safe, informed changes without extensive codebase exploration.

This project is an OpenWrt feed package: a LuCI app for the microsocks SOCKS5 proxy ([ADR-001](decisions/001-coexist-with-upstream-package.md)). Users define any number of proxy instances as named UCI sections; the init script turns every enabled section into its own procd-supervised `microsocks` process ([ADR-002](decisions/002-named-procd-instance-per-section.md)), enabled strictly per instance ([ADR-003](decisions/003-per-instance-enabled-no-master-switch.md)). microsocks reads no configuration file and has no reload protocol — every setting change is a process restart with a new command line ([ADR-004](decisions/004-superset-option-surface.md)). There are no generated configs, no subscription machinery, and no ucode helper tools. The system spans exactly two planes: browser → uhttpd/rpcd → LuCI view (client-side JS) → UCI, and procd → init.d → N `microsocks` processes. Specs therefore treat the **UCI schema and the UCI → argv mapping** as the first-class cross-process contracts.

## Principles

1. **Self-standing documents** — specs are NOT generated from code. They describe intended behavior; a discrepancy between spec and code indicates a bug (in the code or the spec — determine by context).
2. **Agent-optimized** — predictable structure, explicit cross-references, no filler prose. Every section has a purpose.
3. **Living documents** — updated after code changes that alter documented behavior. Never silently drifting.
4. **Domain-based** — organized by conceptual domains, NOT by file/directory structure.
5. **Contracts are first-class** — cross-process interfaces (the UCI schema and the UCI → argv mapping) deserve their own documents.

## File Organization

```
specs/
├── META.md                                  this file
├── INDEX.md                                 navigation: task -> spec file(s)
│
├── architecture/                            system-level concerns
│   ├── overview.md                          components and process topology
│   ├── data-flow.md                         apply/restart pipeline, per-instance lifecycle
│   ├── security-model.md                    privileges, ACL, credentials, network exposure
│   └── ci-release.md                        release CI: tag → SDK build → apk artifact
│
├── domains/                                 conceptual functional areas (single-file)
│   ├── instance-lifecycle.md                init.d: procd wrapper spawning N instances
│   └── luci-admin-ui.md                     LuCI view, menu.d, acl.d
│
├── contracts/                               interfaces across process boundaries
│   ├── uci-schema.md                        UCI sections, options, defaults, validation
│   └── uci-argv-mapping.md                  option -> microsocks argv flag mapping
│
└── decisions/                               Architecture Decision Records
    ├── _template.md                         ADR template
    ├── 001-coexist-with-upstream-package.md
    ├── 002-named-procd-instance-per-section.md
    ├── 003-per-instance-enabled-no-master-switch.md
    ├── 004-superset-option-surface.md
    └── 005-release-ci-sdk-container.md
```

The layout above exists in full: [INDEX.md](INDEX.md), `architecture/`, `domains/`, `contracts/` and `decisions/` are all in place. Every addition or removal updates this tree, [INDEX.md](INDEX.md), and converts backticked path mentions into live links. The agent entry point is `AGENTS.md` at the repository root; it points to [INDEX.md](INDEX.md) (navigation) and this file (formats and rules). There is intentionally no `WORKFLOW.md` — `AGENTS.md` is the documented spec-system entry point.

## Naming Conventions

- Files: `kebab-case.md`
- Directories within `domains/`: created when a domain requires multiple files (none today)
- `README.md` inside a domain directory: overview and entry point for that domain (unused today; single-file domains are the norm here)
- `_template.md` prefix: template files (not actual specs)
- ADR files: `NNN-kebab-case-slug.md` (three-digit number, kebab-case slug; numbers are unique tree-wide — a duplicate reaching the tree is resolved by renumbering the second-landed record)

## Document Formats

### Domain README (`domains/*.md` or `domains/*/README.md`)

Required sections in order:

```markdown
# [Domain Name]

## Purpose

1-3 sentences. What this domain does in the system.

## Key Files

- `path/from/repo/root/file.ext` — role description

## Core Types

Key type definitions (code blocks) with brief explanations.

## Flow

ASCII diagram or numbered sequence showing the primary happy path.

## Invariants

Bullet list of properties that ALWAYS hold. Use affirmative phrasing.

## Configuration

Key parameters from configuration with defaults and valid values.

## Extension Points

How to add new behavior without breaking existing functionality.

## Related Specs

- [link](relative/path.md) — context of relationship
```

### Domain Detail (`domains/*/<name>.md`)

For individual components within a multi-file domain:

```markdown
# [Component Name]

## Role

1 sentence: what this component does within its domain.

## Key Files

- `path/to/file.ext` — description

## Behavior

Detailed description. May include:
- State machines (ASCII)
- Decision tables
- Pseudocode
- Sequence diagrams

## Error Handling

How this component handles and propagates errors.

## Invariants

Properties that always hold for this component.

## Related Specs

- [link](relative/path.md) — relationship context
```

### Contract (`contracts/*.md`)

```markdown
# Contract: [Layer A] <-> [Layer B]

## Boundary Rule

One sentence: direction of dependency and what is NOT allowed.

## Interfaces

| Interface | Package | Consumed By | Purpose |
| --------- | ------- | ----------- | ------- |

## Initialization

How components are wired together at startup.

## Data Flow Across Boundary

What data crosses the boundary, in what form, in which direction.

## Error Propagation

Rules for wrapping/transforming errors at this boundary.

## Breaking Change Checklist

If you change X, you MUST also update Y.
```

### Architecture (`architecture/*.md`)

```markdown
# [Topic]

## Context

Why this architectural aspect matters.

## [Main Content]

Diagrams, rules, descriptions. Structure varies by topic.

## Invariants

Architectural rules that must never be violated.

## Anti-Patterns

What NOT to do, with brief explanation of why.
```

### ADR (`decisions/NNN-slug.md`)

```markdown
# ADR-NNN: [Title]

## Status

Accepted | Superseded by [NNN](./NNN-slug.md)

## Context

The problem or question that required a decision.

## Decision

What was decided.

## Consequences

Positive and negative impacts on the codebase.

## Alternatives Considered

What was evaluated and why it was rejected.
```

## Cross-References

- Always use relative paths from the `specs/` directory
- Format: `[display text](relative/path.md)`
- For intra-file section references: `[display text](relative/path.md#section-name)` (lowercase, hyphens)
- Files that do not exist yet are referenced as backticked paths (never as links) until they are created
- When referencing source code: backtick path from repo root, e.g. `luci-app-microsocks/htdocs/luci-static/resources/view/microsocks-app/main.js`

## Update Protocol

### When to update specs

- After any change that alters documented behavior, in particular:
  - A UCI section type, option, default, or validation changes → [contracts/uci-schema.md](contracts/uci-schema.md) plus the reading specs ([domains/luci-admin-ui.md](domains/luci-admin-ui.md), [domains/instance-lifecycle.md](domains/instance-lifecycle.md))
  - The UCI → argv mapping, the start/stop/reload flow, or per-instance supervision changes → [contracts/uci-schema.md](contracts/uci-schema.md), [domains/instance-lifecycle.md](domains/instance-lifecycle.md), [architecture/data-flow.md](architecture/data-flow.md)
  - A flag added to (or removed from) the `microsocks` binary or the upstream init's option surface changes → re-verify the superset claim in [ADR-004](decisions/004-superset-option-surface.md) and update [contracts/uci-schema.md](contracts/uci-schema.md)
- After adding/removing/renaming interfaces that appear in a contract
- After changing architectural boundaries or invariants
- After a decision that passes the ADR bar — constrains work beyond the immediate change (cross-domain, cross-cutting, or hard to reverse) AND had real alternatives considered and rejected, or contradicts/supersedes an existing ADR or documented invariant — create an ADR; otherwise record it in the affected domain spec

### How to update

1. Read the current spec fully before modifying
2. Preserve the document format (sections, ordering) defined in this META.md
3. Update cross-references if file paths changed
4. After adding or removing a spec file, update [INDEX.md](INDEX.md) and the File Organization tree in this file
5. ADRs with `Status: Accepted` are immutable; create a new ADR to supersede

## Validation checklist

- [ ] All sections from the template are present
- [ ] Cross-references point to existing files
- [ ] Code paths in Key Files are accurate
- [ ] Invariants are stated affirmatively
- [ ] INDEX.md reflects the current file set
