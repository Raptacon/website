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
  // "self": the person reports it themselves ("I've done this").
  verify_method?: string;
  // Prerequisite item ids.
  requires?: string[];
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
  // The skill's home tree, for its link to the skill tree.
  treeId: string;
  status: "complete" | "in_progress" | "todo";
  completedAt: string | null;
  verifiedBy: string;
  partsDone: number;
  partsTotal: number;
  value: string;
  // Reported by the person themselves, so they can record or undo it.
  selfReport: boolean;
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
// holding a board role, plus the conditions they hold (ccsd-volunteer), which
// items name for conditional roles.
export function memberRoles(
  kinds: string[],
  boardMember: boolean,
  conditions: string[] = [],
): string[] {
  const roles = new Set([...kinds, ...conditions]);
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
    treeId: item.tree_id,
    status: s ? s.status : "todo",
    completedAt: s?.completed_at ?? null,
    verifiedBy: s?.verified_by ?? "",
    partsDone: s?.parts_done ?? 0,
    partsTotal: s?.parts_total ?? 0,
    value: s?.value ?? "",
    selfReport: item.verify_method === "self",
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

// Onboarding items that hold someone back, shown as notices above their
// progress until done. Add an item here to give it a notice.
export const NOTICE_ITEMS: Record<string, { title: string; text: string }> = {
  "onb-handbook": {
    title: "This season's team handbook isn't signed yet",
    text: "Read and sign the handbook for this season. A lead mentor can send you the link.",
  },
  "onb-first-consent": {
    title: "FIRST consent isn't done yet",
    text: "FIRST needs a parent or guardian's consent in the FIRST Dashboard (my.firstinspires.org) before a student can go to events.",
  },
  "onb-emergency-info": {
    title: "No emergency contact on file",
    text: "Add an emergency contact, and any medical information we should know, to your sign-up. A lead mentor can update it for you.",
  },
  "onb-dues": {
    title: "Team dues aren't paid yet",
    text: "Pay through the team store, or talk to a lead mentor about a payment plan or scholarship.",
  },
  "onb-safety-test": {
    title: "Safety test not passed yet",
    text: "Pass the team safety test before working in the shop. Ask the safety mentor or a lead mentor to take it.",
  },
  "onb-shop-orientation": {
    title: "Shop safety orientation not done yet",
    text: "Do the shop safety orientation before using shop tools. Ask the safety mentor or a lead mentor.",
  },
};

export interface Notice {
  id: string;
  title: string;
  text: string;
}

// The notices for one person: each NOTICE_ITEMS item in the catalog that
// applies to their roles and isn't complete, in NOTICE_ITEMS order.
export function notices(
  items: SkillItem[],
  statuses: SkillStatus[],
  roles: string[],
): Notice[] {
  const byId = new Map(items.map((i) => [i.id, i]));
  const done = new Set(
    statuses.filter((s) => s.status === "complete").map((s) => s.item_id),
  );
  return Object.entries(NOTICE_ITEMS)
    .filter(([id]) => {
      const item = byId.get(id);
      return item && appliesTo(item, roles) && !done.has(id);
    })
    .map(([id, n]) => ({ id, ...n }));
}

export interface PendingReport {
  item_id: string;
  action: string;
  recorded_at: string;
}

// The roster's statuses with the person's own self-reports that it hasn't
// copied yet laid over them (the roster catches up within 15 minutes): the
// latest report per item wins, done or undone.
export function withPendingReports(
  statuses: SkillStatus[],
  pending: PendingReport[],
): SkillStatus[] {
  const latest = new Map<string, PendingReport>();
  for (const r of [...pending].sort((a, b) =>
    a.recorded_at.localeCompare(b.recorded_at),
  ))
    latest.set(r.item_id, r);
  const out = statuses.filter((s) => !latest.has(s.item_id));
  for (const [itemId, r] of latest) {
    if (r.action !== "complete") continue;
    out.push({
      item_id: itemId,
      status: "complete",
      completed_at: r.recorded_at,
      parts_done: 0,
      parts_total: 0,
      value: "",
      verified_by: "",
    });
  }
  return out;
}

export interface NextStep {
  id: string;
  name: string;
  // The skill's home tree, for its link to the skill tree.
  treeId: string;
  why: string;
  // Something holding them back (unfinished required onboarding).
  hold: boolean;
}

// "Next up": at most three suggestions, most useful first: the first
// unfinished required onboarding item, the next Baseline item, then skills in
// trees they've started that are in progress or newly open (every
// prerequisite done), furthest-along trees first. Empty slots fill from the
// other groups.
export function nextUp(
  items: SkillItem[],
  statuses: SkillStatus[],
  roles: string[],
): NextStep[] {
  const p = buildProgress(items, statuses, roles);
  const done = new Set(
    statuses.filter((s) => s.status === "complete").map((s) => s.item_id),
  );
  const byId = new Map(items.map((i) => [i.id, i]));
  const onbDone = p.onboarding.filter((i) => i.status === "complete").length;

  const onboarding: NextStep[] = p.onboarding
    .filter((i) => i.status !== "complete")
    .map((i) => ({
      id: i.id,
      name: i.name,
      treeId: i.treeId,
      why: `Onboarding · ${onbDone} of ${p.onboarding.length} done`,
      hold: true,
    }));
  const baseline: NextStep[] = p.baseline
    ? p.baseline.next.map((i) => ({
        id: i.id,
        name: i.name,
        treeId: i.treeId,
        why: `Next in Baseline · ${p.baseline!.done} of ${p.baseline!.total} done`,
        hold: false,
      }))
    : [];

  const started = new Map(p.trees.map((t) => [t.id, t]));
  const status = new Map(statuses.map((s) => [s.item_id, s]));
  const open = [...items]
    .filter(
      (i) =>
        started.has(i.tree_id) &&
        !i.baseline &&
        !done.has(i.id) &&
        i.verify_method !== "auto" &&
        appliesTo(i, roles) &&
        (i.requires ?? []).every((r) => done.has(r)),
    )
    .sort(
      (a, b) =>
        Number(status.has(b.id)) - Number(status.has(a.id)) ||
        started.get(b.tree_id)!.done - started.get(a.tree_id)!.done ||
        a.sort_order - b.sort_order,
    )
    .map((i): NextStep => {
      const t = started.get(i.tree_id)!;
      const s = status.get(i.id);
      const reqs = i.requires ?? [];
      const last = reqs.length ? byId.get(reqs[reqs.length - 1]) : undefined;
      const where = `${t.name}, ${t.done} done`;
      return {
        id: i.id,
        name: i.name,
        treeId: i.tree_id,
        why: s
          ? s.parts_total
            ? `In progress: ${s.parts_done} of ${s.parts_total} parts · ${where}`
            : `In progress · ${where}`
          : last
            ? `Open now: you finished ${last.name} · ${where}`
            : `Next in ${where}`,
        hold: false,
      };
    });

  const picked: NextStep[] = [];
  const take = (list: NextStep[], n: number) => {
    for (const step of list) {
      if (picked.length >= 3 || n <= 0) return;
      if (picked.some((x) => x.id === step.id)) continue;
      picked.push(step);
      n--;
    }
  };
  take(onboarding, 1);
  take(baseline, 1);
  take(open, 3);
  take(onboarding, 3);
  take(baseline, 3);
  return picked;
}
