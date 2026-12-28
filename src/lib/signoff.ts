// The sign-off screen's choices, from what my_signoff_skills and
// signoff_people return (onboarding ADR 0008). No I/O, so it's tested on its
// own (test/signoff.test.mjs). The database decides what's allowed; this only
// offers what it would accept.

export type Result = "passed" | "not_yet" | "revoke";

export interface SignoffPart {
  id: string;
  name: string;
  can_pass: boolean;
}

export interface SignoffSkill {
  id: string;
  name: string;
  tree_id: string;
  tree_name: string;
  // From the skill tree: what it is and how it's checked.
  description: string;
  safety: boolean;
  can_pass: boolean;
  can_revoke: boolean;
  parts: SignoffPart[];
}

export interface SignoffPerson {
  id: string;
  name: string;
  status: "complete" | "in_progress" | "todo";
  parts_done: number;
  parts_total: number;
  missing: string[];
  // Usually-expected tier hours not reached; a warning, not a block.
  hours_warning: string | null;
  own_child: boolean;
}

// The results this skill (or part) may be given.
export function allowedResults(skill: SignoffSkill, partId: string): Result[] {
  const part = skill.parts.find((p) => p.id === partId);
  const canPass = part
    ? part.can_pass
    : skill.parts.length
      ? false
      : skill.can_pass;
  const out: Result[] = [];
  if (canPass) out.push("passed", "not_yet");
  if (skill.can_revoke) out.push("revoke");
  return out;
}

// Whether someone has the skill (or some of its parts) to revoke.
function hasSome(p: SignoffPerson): boolean {
  return p.status === "complete" || p.parts_done > 0;
}

// Who to list: matching the search; for a revoke, only people with something
// to revoke; otherwise people who already have it only when asked.
export function visiblePeople(
  people: SignoffPerson[],
  result: Result,
  showDone: boolean,
  query: string,
): { shown: SignoffPerson[]; doneCount: number } {
  const q = query.trim().toLowerCase();
  const matching = people.filter((p) => p.name.toLowerCase().includes(q));
  const done = (p: SignoffPerson) => p.status === "complete";
  return {
    shown: matching.filter((p) =>
      result === "revoke" ? hasSome(p) : showDone || !done(p),
    ),
    doneCount: matching.filter(done).length,
  };
}

// Why someone can't be ticked, or "": their own child, or for a pass,
// prerequisites they haven't finished (unless a lead mentor is passing them
// anyway).
export function blockedReason(
  p: SignoffPerson,
  result: Result = "passed",
  overriding = false,
): string {
  if (p.own_child) return "Your child. Another mentor signs them off.";
  if (result === "passed" && p.missing.length && !overriding)
    return `Needs first: ${p.missing.join(", ")}`;
  return "";
}

// What to note on someone's row for a pass: the prerequisites a lead mentor
// is passing them without, or a tier hours warning.
export function prerequisiteWarning(
  p: SignoffPerson,
  result: Result,
  overriding = false,
): string {
  if (result !== "passed") return "";
  if (overriding && p.missing.length)
    return `Passing without: ${p.missing.join(", ")}`;
  return p.hours_warning ?? "";
}

export function submitLabel(result: Result, count: number): string {
  const verb =
    result === "revoke"
      ? "Revoke"
      : result === "not_yet"
        ? "Record not yet"
        : "Sign off";
  return count
    ? `${verb} · ${count} ${count === 1 ? "person" : "people"}`
    : verb;
}

export function doneHeading(result: Result, what: string): string {
  return result === "revoke"
    ? `Revoked ${what}`
    : result === "not_yet"
      ? `Recorded “not yet” for ${what}`
      : `Signed off ${what}`;
}

// record_signoffs' refusal without its reason code:
// "signoff refused (self): you can't…" → "You can't…".
export function refusalText(message: string): string {
  const m = message.match(/^signoff refused \([a-z-]+\): (.*)$/s);
  const text = m ? m[1] : message;
  return text.charAt(0).toUpperCase() + text.slice(1);
}

// The skill a link names: "#prog-git" on this page, or "#signoff-prog-git"
// as the skill tree links to the members page.
export function skillIdFromHash(hash: string): string | null {
  let decoded: string;
  try {
    decoded = decodeURIComponent(hash);
  } catch {
    return null;
  }
  const m = decoded.match(/^#(?:signoff-)?([a-z0-9][a-z0-9-]*)$/);
  return m ? m[1] : null;
}

// A skill's details in the skill tree (its home tree's page): what it is,
// how to learn it and who signs it off. The skill tree's front page when the
// tree isn't known.
export const SKILL_TREE_SITE = "https://skills.raptacon.com/";

export function skillTreeUrl(treeId: string, id: string): string {
  if (!/^[a-z0-9-]+$/.test(treeId)) return SKILL_TREE_SITE;
  return `${SKILL_TREE_SITE}${treeId}_student.html#${encodeURIComponent(id)}`;
}

// A short line from a description: its first sentence, cut at a word with
// "…" when longer than max characters.
export function summary(text: string, max = 140): string {
  const t = text.trim().replace(/\s+/g, " ");
  const end = t.search(/[.!?](\s|$)/);
  const first = end === -1 ? t : t.slice(0, end + 1);
  if (first.length <= max) return first;
  const cut = first.slice(0, max - 1);
  const space = cut.lastIndexOf(" ");
  return `${(space > max / 2 ? cut.slice(0, space) : cut).replace(/[\s,;:]+$/, "")}…`;
}

// Names for a list line: the first few, then "+N more".
export function namesPreview(names: string[], shown = 4): string {
  if (names.length <= shown) return names.join(", ");
  return `${names.slice(0, shown).join(", ")} +${names.length - shown} more`;
}

// A skill on "Ready for you to sign off" (signoff_ready).
export interface ReadySkill {
  id: string;
  name: string;
  tree_id: string;
  tree_name: string;
  description: string;
  // No prerequisites: everyone it's for is ready.
  open_to_all: boolean;
  // The signed-in person may pass it only as the lead mentor; signers are who
  // its own rule allows, to ask first.
  reminder: boolean;
  signers: string[];
  people: { id: string; name: string }[];
}

// Ready skills in three groups: ones people reached by finishing
// prerequisites, ones open to everyone (good for one group session), and
// reminders for the lead mentor of skills their own signers should pass.
export function splitReady(skills: ReadySkill[]): {
  earned: ReadySkill[];
  open: ReadySkill[];
  reminders: ReadySkill[];
} {
  const own = skills.filter((s) => !s.reminder);
  return {
    earned: own.filter((s) => !s.open_to_all),
    open: own.filter((s) => s.open_to_all),
    reminders: skills.filter((s) => s.reminder),
  };
}

// Who to ask about a reminder.
export function askLine(signers: string[]): string {
  return signers.length
    ? `Ask ${namesPreview(signers, 3)}`
    : "Nobody holds the role that signs this yet: check the Roles tab";
}
