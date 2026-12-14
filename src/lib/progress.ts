// What "My progress" shows for one person, from the skill catalog and their
// status rows: the onboarding checklist for their member roles, Baseline
// (students), and each other tree they've started. No I/O, so it's tested
// on its own (test/progress.test.mjs).

export interface SkillItem {
  id: string;
  name: string;
  tree_id: string;
  tree_name: string;
  sort_order: number;
  baseline: boolean;
  roles: string[];
  required: boolean;
  side_quest: boolean;
}

export interface SkillStatus {
  item_id: string;
  status: "complete" | "in_progress";
  completed_at: string | null;
  parts_done: number;
  parts_total: number;
  value: string;
  verified_by: string;
}

export interface ProgressItem {
  id: string;
  name: string;
  status: "complete" | "in_progress" | "todo";
  completedAt: string | null;
  verifiedBy: string;
  partsDone: number;
  partsTotal: number;
  value: string;
}

export interface TreeProgress {
  id: string;
  name: string;
  done: number;
  inProgress: number;
  items: ProgressItem[];
}

export interface Progress {
  onboarding: ProgressItem[];
  baseline: { done: number; total: number; next: ProgressItem[] } | null;
  trees: TreeProgress[];
}

export const ONBOARDING_TREE = "onboarding";
export const BASELINE_TREE = "baseline";

// Member roles from a person's membership kinds, plus "board" for anyone
// holding a board role.
export function memberRoles(kinds: string[], boardMember: boolean): string[] {
  const roles = new Set(kinds);
  if (boardMember) roles.add("board");
  return [...roles];
}

function appliesTo(item: SkillItem, roles: string[]): boolean {
  return !item.roles.length || item.roles.some((r) => roles.includes(r));
}

function toItem(item: SkillItem, s: SkillStatus | undefined): ProgressItem {
  return {
    id: item.id,
    name: item.name,
    status: s ? s.status : "todo",
    completedAt: s?.completed_at ?? null,
    verifiedBy: s?.verified_by ?? "",
    partsDone: s?.parts_done ?? 0,
    partsTotal: s?.parts_total ?? 0,
    value: s?.value ?? "",
  };
}

export function buildProgress(
  items: SkillItem[],
  statuses: SkillStatus[],
  roles: string[],
): Progress {
  const byItem = new Map(statuses.map((s) => [s.item_id, s]));
  const sorted = [...items].sort((a, b) => a.sort_order - b.sort_order);

  const onboarding = sorted
    .filter(
      (i) =>
        i.tree_id === ONBOARDING_TREE &&
        appliesTo(i, roles) &&
        (i.required || byItem.has(i.id)),
    )
    .map((i) => toItem(i, byItem.get(i.id)));

  let baseline: Progress["baseline"] = null;
  if (roles.includes("student")) {
    const all = sorted
      .filter((i) => i.baseline)
      .map((i) => toItem(i, byItem.get(i.id)));
    if (all.length) {
      baseline = {
        done: all.filter((i) => i.status === "complete").length,
        total: all.length,
        next: all.filter((i) => i.status !== "complete"),
      };
    }
  }

  const trees = new Map<string, TreeProgress>();
  for (const item of sorted) {
    const s = byItem.get(item.id);
    if (!s || item.tree_id === ONBOARDING_TREE || item.baseline) continue;
    const t = trees.get(item.tree_id) ?? {
      id: item.tree_id,
      name: item.tree_name || item.tree_id,
      done: 0,
      inProgress: 0,
      items: [],
    };
    if (s.status === "complete") t.done++;
    else t.inProgress++;
    t.items.push(toItem(item, s));
    trees.set(item.tree_id, t);
  }

  return { onboarding, baseline, trees: [...trees.values()] };
}

// "38.5 hours this season · 112 all time"
export function hoursLine(season: number, allTime: number): string {
  const n = (h: number) => (Number.isInteger(h) ? String(h) : h.toFixed(1));
  return `${n(season)} hours this season · ${n(allTime)} all time`;
}

// The skill a portal link names ("#skill-prog-python-basics", ADR 0006 in
// raptacon-onboarding-system), or null. Skill ids are lowercase letters,
// digits and hyphens.
export function skillIdFromHash(hash: string): string | null {
  const m = /^#skill-([a-z0-9][a-z0-9-]*)$/.exec(hash);
  return m ? m[1] : null;
}

export interface LinkedSkill {
  item: ProgressItem;
  treeName: string;
  // Whether the skill applies to the person's member roles.
  forRoles: boolean;
}

// A linked skill with the person's status, whether or not My progress lists
// it (untouched skills in other trees, finished Baseline skills); null when
// the catalog doesn't have it.
export function linkedSkill(
  items: SkillItem[],
  statuses: SkillStatus[],
  roles: string[],
  id: string,
): LinkedSkill | null {
  const item = items.find((i) => i.id === id);
  if (!item) return null;
  return {
    item: toItem(
      item,
      statuses.find((s) => s.item_id === id),
    ),
    treeName: item.tree_name || item.tree_id,
    forRoles: appliesTo(item, roles),
  };
}

// A Date for a value from the database: a timestamp is parsed as is; a
// plain date ("2026-12-12") is that calendar day here, not midnight UTC
// (which is the evening before in the Americas). null when empty or
// unreadable.
export function parseDate(value: string | null): Date | null {
  if (!value) return null;
  const plain = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  const d = plain
    ? new Date(Number(plain[1]), Number(plain[2]) - 1, Number(plain[3]))
    : new Date(value);
  return isNaN(d.getTime()) ? null : d;
}
