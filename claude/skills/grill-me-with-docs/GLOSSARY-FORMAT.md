# GLOSSARY.md Format

## Structure

```md
# {Context Name}

{One or two sentence description of what this context is and why it exists.}

## Language

**Order**:
A customer's request to purchase one or more items.
_Avoid_: Purchase, transaction

**Invoice**:
A request for payment sent to a customer after delivery.
_Avoid_: Bill, payment request

**Customer**:
A person or organization that places orders.
_Avoid_: Client, buyer, account

## Relationships

- An **Order** produces one or more **Invoices**
- An **Invoice** belongs to exactly one **Customer**

## Example dialogue

> **Dev:** "When a **Customer** places an **Order**, do we create the **Invoice** immediately?"
> **Domain expert:** "No — an **Invoice** is only generated once a **Fulfillment** is confirmed."

## Flagged ambiguities

- "account" was used to mean both **Customer** and **User** — resolved: these are distinct concepts.
```

## Rules

- **Be opinionated.** When multiple words exist for the same concept, pick the best one and list the others as aliases to avoid.
- **Flag conflicts explicitly.** If a term is used ambiguously, call it out in "Flagged ambiguities" with a clear resolution.
- **Keep definitions tight.** One sentence max. Define what it IS, not what it does.
- **No spec.** No build flags, paths, test labels, thresholds, or rules for when to do something — those belong in code, tests, or an ADR. An _Avoid_ line names wrong words and misreadings, not wrong actions.
- **Show relationships.** Use bold term names and express cardinality where obvious.
- **Only include terms specific to this project's context.** General programming concepts (timeouts, error types, utility patterns) don't belong even if the project uses them extensively. Before adding a term, ask: is this a concept unique to this context, or a general programming concept? Only the former belongs.
- **Group terms under subheadings** when natural clusters emerge. If all terms belong to a single cohesive area, a flat list is fine.
- **Write an example dialogue.** A conversation between a dev and a domain expert that demonstrates how the terms interact naturally and clarifies boundaries between related concepts.

## Single vs multi-context

**Single context (default):** One `GLOSSARY.md` at the project's context root, `~/repos/context/<project>/GLOSSARY.md`.

**Multiple contexts:** A `GLOSSARY-MAP.md` at the project's context root lists the contexts, where they live both externally and in the repo, and how they relate:

```md
# Context Map

## Contexts

- **Ordering** → [./ordering/GLOSSARY.md](./ordering/GLOSSARY.md), in repo: `src/ordering/`
- **Billing** → [./billing/GLOSSARY.md](./billing/GLOSSARY.md), in repo: `src/billing/`
- **Fulfillment** → [./fulfillment/GLOSSARY.md](./fulfillment/GLOSSARY.md), in repo: `src/fulfillment/`

## Relationships

- **Ordering → Fulfillment**: Ordering emits `OrderPlaced` events; Fulfillment consumes them to start picking
- **Fulfillment → Billing**: Fulfillment emits `ShipmentDispatched` events; Billing consumes them to generate invoices
- **Ordering ↔ Billing**: Shared types for `CustomerId` and `Money`
```

The skill infers which structure applies:

- If `GLOSSARY-MAP.md` exists at the project's context root, read it to find contexts
- If only `GLOSSARY.md` exists at the project's context root, single context
- If neither exists, create `GLOSSARY.md` lazily when the first term is resolved

When multiple contexts exist, infer which one the current topic relates to from the files and modules under discussion. If unclear, ask.
