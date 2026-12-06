// Keeps compaction summaries from growing without bound.
//
// Pi appends <read-files> and <modified-files> lists to every default compaction summary, and carries both lists
// forward from the previous compaction. Nothing is ever dropped from them. The model also tends to copy the previous
// summary's lists into its new text. A seat that reads many files (frames, sheets, renders) ends up with a summary
// that is mostly paths. On 2026-12-06 one seat's summary was 356 kB, 73% of it paths. After every compaction its
// context sat near its route's real limit, so the seat compacted every few minutes, then failed every request with
// context_length_exceeded.
//
// Before each default compaction, this extension:
// - strips both lists from the previous summary, so the model does not copy them;
// - caps each carried list to its most recent entries.
// Pi still appends the capped lists itself.
const KEEP_READ = 80;
const KEEP_MODIFIED = 80;
const LIST_BLOCK = /\n*<(read-files|modified-files)>[\s\S]*?<\/\1>\n*/g;

function keepLast(set, n) {
  if (!(set instanceof Set) || set.size <= n) return;
  const recent = [...set].slice(-n);
  set.clear();
  for (const item of recent) set.add(item);
}

export default function compactionFilecap(pi) {
  pi.on("session_before_compact", async (event) => {
    const prep = event?.preparation;
    if (!prep) return;
    if (typeof prep.previousSummary === "string") {
      prep.previousSummary = prep.previousSummary.replace(LIST_BLOCK, "\n\n").trimEnd();
    }
    const ops = prep.fileOps;
    if (ops) {
      keepLast(ops.read, KEEP_READ);
      keepLast(ops.written, KEEP_MODIFIED);
      keepLast(ops.edited, KEEP_MODIFIED);
    }
  });
}
