# Architecture

The website is a static Astro site: public pages at `raptacon.com`, and the members portal at `raptacon.com/members`. The portal's pages call Supabase directly with the signed-in user's session; there is no server of our own. Postgres row-level security decides what each person can read, and functions in the `private` schema (which the API doesn't expose) do the few things that need more rights.

The roster side (what the onboarding system sends, and when) is in [Raptacon/raptacon-onboarding-system](https://github.com/Raptacon/raptacon-onboarding-system), `docs/MEMBERS_PORTAL.md`, with the decisions in its ADR 0002 (Supabase) and ADR 0003 (who the portal trusts).

## System

```mermaid
flowchart LR
  B["Browser<br/>raptacon.com/members"] -->|"publishable key + session"| API["Supabase API<br/>(PostgREST, Auth)"]
  B -->|"Sign in with GitHub"| GH["GitHub OAuth"]
  GH --> API
  API --> DB[("Postgres<br/>RLS on every table")]
  AS["Onboarding system<br/>(Apps Script, every 15 min)"] -->|"secret key: rpc/sync_roster"| API
  AS --> MR[("Master Roster<br/>source of truth")]
```

- **The browser** holds only the publishable key. Everything it reads goes through row-level security as the signed-in user.
- **The sync** holds a secret key (service role) and calls `sync_roster`, the only writer of people, memberships, roles and sign-in keys.
- **Signed-out visitors** have no privileges on any table.

## Schema

```mermaid
erDiagram
  people ||--o{ memberships : "has"
  people ||--o{ memberships : "is the student of"
  people ||--o{ role_holders : "holds"
  roles ||--o{ role_holders : "held by"
  people ||--o{ sign_in_keys : "recognised by"
  people ||--o| account_links : "linked to one account"
  auth_users ||--o| account_links : "links"
  auth_users ||--o{ auth_identities : "signs in with"
  auth_users ||--o| link_refusals : "refused"
  people ||--o{ link_refusals : "matched"
  people ||--o{ skill_status : "has progress"
  skill_items ||--o{ skill_status : "for"
  skill_items ||--o{ skill_parts : "has"
  people ||--o{ skill_signoffs : "signed off"
  people ||--o{ skill_signoffs : "signed by"
  people ||--o| person_hours : "has"

  people {
    uuid id PK
    text roster_key UK "HMAC of the roster's Person Key"
    text display_name
    text status "active or inactive"
    bool mentor_ypp_pending "a mentor without FIRST YPP yet"
    bool parent_unlinked "a parent no student's sign-up names"
  }
  memberships {
    uuid person_id FK
    enum kind "student, parent, mentor, volunteer"
    uuid student_id FK "parent memberships only"
  }
  roles {
    text id PK "board-treasurer, subteam-lead:programming"
    text name
    text category "board, lead, committee, subteam-mentor"
    text role "Roles-tab role: subteam-lead"
    text tree "skill-tree id of its subteam, or blank"
  }
  role_holders {
    uuid person_id FK
    text role_id FK
  }
  sign_in_keys {
    text kind PK "github or email"
    text value PK "lowercase"
    uuid person_id FK
  }
  account_links {
    uuid auth_user_id PK
    uuid person_id UK "one account per person"
    text matched_kind
    text matched_value
    timestamptz announced_at
  }
  link_refusals {
    uuid auth_user_id PK
    uuid person_id FK
    text provider_account_id "GitHub numeric user ID"
    int attempts
    timestamptz announced_at
  }
  skill_items {
    text id PK "skill-tree item id"
    text tree_id
    bool baseline
    text_array roles "member roles it applies to"
    text visibility "public, team, mentors, self"
    text verify_method "signoff, auto, self, signature"
    jsonb verify_by "who may sign it off"
    text_array requires "prerequisite item ids"
    bool safety "any mentor or the safety captain may revoke"
  }
  skill_signoffs {
    uuid id PK
    timestamptz recorded_at
    uuid person_id FK
    text item_id "no FK: outlives the item"
    text part
    text action "complete, progress or revoke"
    uuid verifier_id FK
    text verifier_name
    timestamptz copied_at "copied to SkillEvents"
  }
  skill_parts {
    text item_id PK
    text id PK
    text name
    jsonb verify_by "who may sign this part off"
  }
  skill_status {
    uuid person_id PK
    text item_id PK
    text status "complete or in_progress"
    timestamptz completed_at
    text verified_by "display name"
  }
  person_hours {
    uuid person_id PK
    numeric season_hours
    numeric all_time_hours
    timestamptz last_checkin
  }
  auth_users {
    uuid id PK
    text email
  }
  auth_identities {
    text provider "github"
    text provider_id "permanent account ID"
    jsonb identity_data "user_name from GitHub"
  }
```

- `people`, `memberships`, `roles` and `role_holders` are a read copy of the roster, replaced by each sync. People the sync no longer sends become inactive, not deleted, so their account links survive.
- `skill_items`, `skill_parts`, `skill_status` and `person_hours` are a read copy of the skill-tree catalog, the roster's SkillStatus and check-in hours, replaced by `sync_skills` each sync. The catalog and its parts, including each one's sign-off rule (`verify_by`, the skill tree's `verify.by`), are readable by anyone signed in; progress and hours follow "who sees whom" below. The catalog's season and version are kept in `private.skill_catalog`, which the API can't reach.
- `skill_signoffs` is written only by `record_signoffs()` (onboarding ADR 0008): the signer is the signed-in person, and it checks the catalog's rules (who may pass, revoke, or be signed off) before recording everyone or no one. Signed-in users may call it since the sign-off path's security review (migration `20261231000000_release_signoffs`). The sign-off page (`/members/signoff/`) reads `my_signoff_skills()` (the skills and parts the signed-in person may pass or revoke, and whether signing off is turned on) and `signoff_people(item_id)` (who a skill is for, with status, missing prerequisites and their own child marked). All three apply `record_signoffs`' rules, so a student subteam lead sees the students for their skills without seeing other students anywhere else. `signoff_ready()` feeds the members page's "Ready for you to sign off": for each skill the signed-in person may pass, the people it's for who've finished its prerequisites and don't have it yet (never themselves or their own child), with each skill's description from the skill tree. Skills reached by finishing prerequisites come first; skills with no prerequisites (`open_to_all`) follow as "Anyone can do these", suited to one group session. Each skill links to the sign-off page with those people ticked, and to its details in the skill tree (`skills.raptacon.com/<tree id>_student.html#<id>`). The page shows only while `record_signoffs` is granted to signed-in users; the skill tree's `#signoff-<id>` links on the members page forward to it. Rows are never changed or deleted. People read the sign-offs of anyone they can see, and the ones they signed. The onboarding system copies new rows to the roster's SkillEvents with `take_signoffs()` and `confirm_signoffs()` (service role only). `supabase/tests/signoff-cases.json` holds the cases both systems are tested against; `npm run signoff-cases` regenerates their pgTAP test.
- Items the skill tree marks `verify.method: self` (joining Discord, CCSD training, CPR) are reported by the person: "I've done this" (or "Undo") on their own My progress calls `record_self_report(item_id, done)`, which records only the signed-in person's own self items, in `skill_signoffs` with them as signer. My progress lays their reports the roster hasn't copied yet over its statuses, so the change shows at once.
- A pass (and a self-report) needs its prerequisites, checked by `private.prerequisites(item, person)`: the item's own requires, its home tree's requires (`private.skill_trees`), the tier's tree requirements (`private.skill_tiers`: Journeyman needs every core-knowledge item) and any hours prerequisite in all-time hours, counting anything ever passed (`private.skill_ever`, any season) once its own prerequisites (its requires and its home tree's) count in turn, down the whole chain. Tier hours block only where a tree sets its own; the defaults warn. A lead mentor may pass anyway with `override_reason`, recorded on the sign-off. The sign-off page, "Ready for you to sign off" and `record_signoffs` all use the same check. The lead mentor may pass any item or part beyond its rule (`private.lead_mentor_may`), except items flagged `safety` and ones whose rule names only board or committee roles; on their "Ready for you to sign off", such skills are reminders that name who the rule allows (`reminder`, `signers`).
- `sign_in_keys` and `link_refusals` are never readable through the API.
- `account_links` and `skill_signoffs` are the only tables the portal itself writes. `account_links`: `link_my_account()` adds a row on a person's first sign-in. Removing one is a lead-mentor action (Supabase dashboard, Table Editor).
- An account belongs to its sign-in provider's permanent account ID (`auth.identities.provider_id`). A GitHub username freed and registered by someone else signs in as a different account, which can't link to a person who is already linked.

## First sign-in

```mermaid
sequenceDiagram
  autonumber
  actor U as Member
  participant W as /members page
  participant GH as GitHub
  participant A as Supabase Auth
  participant L as link_my_account()
  participant DB as Postgres
  U->>W: Sign in with GitHub
  W->>A: signInWithOAuth(github)
  A->>GH: OAuth
  GH-->>A: account ID and username
  A-->>W: session
  W->>L: rpc link_my_account()
  alt account already linked
    L-->>W: linked, person_id
  else GitHub username (from auth.identities) matches a sign-in key
    alt the person has no account yet
      L->>DB: insert account_links
      L-->>W: linked, person_id
    else the person is linked to another account
      L->>DB: upsert link_refusals (attempts + 1)
      L-->>W: already_linked
    end
  else nothing matches
    L-->>W: not_on_roster
  end
  W->>DB: select from people (as the user, through RLS)
  DB-->>W: only the rows this person may see
  Note over DB: The next sync reports the new link (#roster-review) or the refusal (#admin-alerts) once
```

Matching uses only values the provider vouches for: the GitHub username in `auth.identities`, never `user_metadata` (which the user can edit), and an email only once confirmed. Email sign-in is off until emailed sign-in links are built.

## Who sees whom

```mermaid
flowchart TD
  S["Signed-in user"] --> Q1{"Linked to a person?"}
  Q1 -->|no| N["Sees nothing"]
  Q1 -->|yes| SELF["Sees themselves"]
  SELF --> Q2{"Active mentor?<br/>(mentor membership, person active)"}
  Q2 -->|yes| ALL["Sees everyone"]
  Q2 -->|no| Q3{"Parent membership?"}
  Q3 -->|yes| KIDS["Also sees their students"]
  Q3 -->|no| ONLY["Only themselves"]
```

The policies call `private.can_see_person()`, a security definer helper, so a policy can read memberships without recursing into memberships' own policy. The tests in `supabase/tests/database/` check each row of this chart.
