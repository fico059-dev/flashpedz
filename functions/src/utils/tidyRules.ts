/*
 * Tidies a card explanation without AI, using the layouts the bank's
 * AI-written cards follow ("Topic", "Key clues", "Reasoning", "Why the
 * other options are wrong", "Official answer explanation", the emoji
 * variant, PREP "Pearl:/Critique:", "Solution:" ...).
 *
 * It finds the sections, keeps each sentence once (the official wording
 * first), drops filler and clues that only restate the question, and
 * writes the parts in one order with bold headings and bullets.
 */

type Section =
  "answer" | "topic" | "explanation" | "official" | "reasoning" |
  "clues" | "wrong" | "core" | "pearls" | "change" | "solution" |
  "source" | "skip";

/** Heading text (lowercase, no emoji/quotes/colon) → section. */
const headings: Array<[RegExp, Section]> = [
  [/^topic$/, "topic"],
  [/^(explanation|why this answer is correct|why the correct answer is right|critique)$/, "explanation"],
  [/^official answer explanation$/, "official"],
  [/^(reasoning|step-by-step reasoning|step-by-step reasoning to the answer)$/, "reasoning"],
  [/^(key clues|key clues from the stem)$/, "clues"],
  [/^(why the other options are wrong|why other options are wrong|why each other option is wrong|not separately explained in the answer source)$/, "wrong"],
  [/^(core review|core concept|core concept review)$/, "core"],
  [/^(pearls?|prep pearls|high-yield pearls|high-yield exam points)$/, "pearls"],
  [/^what would change the answer\??$/, "change"],
  [/^solution$/, "solution"],
  [/^(references?|abp content specifications\(s\)\/content area)$/, "source"],
];

const emoji = /[\u{1F300}-\u{1FAFF}\u2600-\u27BF]|\uFE0F/gu;

/**
 * The section a line starts, if it is a heading.
 * @param {string} line A line of the answer.
 * @return {Section | null} The section.
 */
export function headingOf(line: string): Section | null {
  const text = line
    .replace(emoji, "")
    .replace(/\*\*|__/g, "")
    .replace(/["“”]/g, "")
    .replace(/[:?]\s*$/, "")
    .trim()
    .toLowerCase();
  if (!text || text.length > 60) return null;
  for (const [pattern, section] of headings) {
    if (pattern.test(text)) return section;
  }
  return null;
}

/** Footnote markers after a sentence: "syndrome.1-5 " / "disease).1 ". */
const footnote = /([a-z)\]])\.(\d+(?:[-–,]\d+)*)(?=\s|$)/g;

/**
 * Removes footnote markers (they are not facts).
 * @param {string} text Any text.
 * @return {string} The text without them.
 */
export function withoutFootnotes(text: string): string {
  return text.replace(footnote, "$1.");
}

/**
 * Splits prose into sentences (not after e.g., vs., decimals...).
 * @param {string} line A line of prose.
 * @return {string[]} Its sentences.
 */
export function splitSentences(line: string): string[] {
  const parts = line.split(
    /(?<!\b(?:e\.g|i\.e|eg|ie|vs|Dr|Fig|approx|St|No|Inc|al|ca))(?<=[.!?])\s+(?=["“(]?[A-Z0-9])/,
  );
  return parts.map((p) => p.trim()).filter(Boolean);
}

/**
 * A sentence simplified for comparing.
 * @param {string} text A sentence.
 * @return {string} Lowercase words.
 */
function norm(text: string): string {
  return withoutFootnotes(text)
    .replace(/\*\*|__|\[\/?\w+(?:=[^\]]*)?\]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9%.]+/g, " ")
    .replace(/\.(?=\s|$)/g, "")
    .trim();
}

function numbers(text: string): Set<string> {
  return new Set(withoutFootnotes(text).match(/\d+(?:\.\d+)?/g) ?? []);
}

function words(text: string): Set<string> {
  return new Set(norm(text).split(" ").filter((w) => w.length > 2));
}

/** Filler that carries no fact. */
const filler: RegExp[] = [
  /^(therefore|thus|hence|so),?\s+(the\s+)?(correct|best|most (likely|accurate|appropriate)|answer|option|choice|true)\b[^0-9]*$/i,
  /^(therefore|thus),?\s+[A-H]\s+is\s+(the\s+)?(correct|best|right)\b[^0-9]*$/i,
  /^(therefore|thus|hence|so),?\s+[^0-9]{0,160}\b(is|are)\s+(the\s+)?(best|correct|right|most (likely|appropriate|accurate))(\s+(answer|choice|option|response|statement|diagnosis|cause|explanation))?\.?$/i,
  /^(the\s+)?question asks\b[^0-9]*$/i,
  /^not separately explained in the answer (pdf|source)\b/i,
  /answer key\b.*\blists option [A-H] as the correct answer\.?$/i,
  /^(which|options:?)$/i,
];

/** Clue lines that only describe the question's options. */
const clueFiller: RegExp[] = [
  /^(the\s+)?options (address|include|cover)\s[^0-9:()]*$/i,
  /^other options (include|are)\s[^0-9:()]*$/i,
];

const optionLine =
  /^(?:[-•*]\s*)?(?:\*\*)?\s*([A-H])[.)]\s+(.*?)\s*(?:\*\*)?$/;

/**
 * Whether a line is a table row, picture or other block kept as it is.
 * @param {string} line A line.
 * @return {boolean} True for tables and pictures.
 */
function isBlock(line: string): boolean {
  return /^\s*\|/.test(line) || /!\[[^\]\n]*\]\(/.test(line) ||
    /^\[(hr|h[1-3]|center|right|quote)\]/.test(line) ||
    /\{[^}]*\}/.test(line);
}

type Unit = {text: string; block: boolean};

/**
 * Tidies one explanation.
 * @param {string} answer The card's answer.
 * @param {string} question The card's question (clues that only repeat it
 *   are dropped).
 * @return {string} The tidied answer (the same text when it doesn't follow
 *   a known layout).
 */
export function tidyByRules(answer: string, question = ""): string {
  const lines = answer.replace(/\r/g, "").split("\n");
  const sections = new Map<Section, string[][]>();
  let current: Section = "explanation";
  let sawHeading = false;
  let answerLine: string | null = null;

  const add = (section: Section, line: string) => {
    const list = sections.get(section) ?? [];
    if (!list.length) list.push([]);
    const group = list[list.length - 1];
    const previous = group[group.length - 1];
    // A sentence wrapped onto the next line ("The labs are" / "classic of").
    if (previous && !isBlock(previous) && !isBlock(line) &&
        !/[.!?:;)\]]$/.test(previous) && /^[a-z]/.test(line)) {
      group[group.length - 1] = `${previous} ${line}`;
    } else {
      group.push(line);
    }
    sections.set(section, list);
  };

  let afterAnswer = false;
  for (const raw of lines) {
    const line = raw.trim();
    if (!line) {
      afterAnswer = false;
      continue;
    }
    if (answerLine === null && /^\**\s*correct answer:?/i.test(line)) {
      answerLine = line;
      afterAnswer = true;
      continue;
    }
    const heading = headingOf(line);
    // The answer sometimes wraps onto the next lines.
    if (afterAnswer && !heading && /^[a-z(]/.test(line) && answerLine) {
      answerLine += " " + line;
      continue;
    }
    afterAnswer = false;
    // "📌 Topic name" before the first heading.
    if (!sawHeading && /^\u{1F4CC}/u.test(line)) {
      add("topic", line.replace(emoji, "").trim());
      continue;
    }
    if (heading) {
      current = heading;
      sawHeading = true;
      continue;
    }
    // "Definition: ..." style lines inside a section keep their label.
    if (/^\S+ · Q\d+/.test(line) || /^(book|pir|manzar|dara|prep)\b.*·/i.test(line)) {
      add("source", line);
      continue;
    }
    add(current, line.replace(/^(?:[\u{1F300}-\u{1FAFF}\u2600-\u27BF]\uFE0F?\s*)+/u, ""));
  }
  if (!sawHeading) return answer;

  // ---- keep each sentence once, in priority order.
  const kept: Array<{norm: string; words: Set<string>; numbers: Set<string>}> = [];
  const questionWords = words(question);
  const isDuplicate = (text: string): boolean => {
    const n = norm(text);
    if (n.length < 12) return false;
    const w = words(text);
    const nums = numbers(text);
    for (const k of kept) {
      const sameNumbers = [...nums].every((x) => k.numbers.has(x));
      if (!sameNumbers) continue;
      if (k.norm === n || (n.length >= 25 && k.norm.includes(n))) return true;
      if (w.size >= 6) {
        let shared = 0;
        for (const x of w) if (k.words.has(x)) shared++;
        if (shared / (w.size + k.words.size - shared) >= 0.85) return true;
      }
    }
    return false;
  };
  const keep = (text: string) => kept.push({
    norm: norm(text), words: words(text), numbers: numbers(text),
  });

  const priority: Section[] = [
    "official", "explanation", "solution", "core", "reasoning", "wrong",
    "pearls", "change", "clues", "topic",
  ];
  const result = new Map<Section, Unit[]>();
  const seenBlocks = new Set<string>();

  for (const section of priority) {
    const out: Unit[] = [];
    for (const group of sections.get(section) ?? []) {
      for (const line of group) {
        if (isBlock(line)) {
          if (!seenBlocks.has(line)) out.push({text: line, block: true});
          seenBlocks.add(line);
          continue;
        }
        if (/^not separately explained in the answer (pdf|source)\b/i
          .test(line.replace(/\*\*/g, ""))) {
          continue;
        }
        const bullet = line.match(/^([-•*]|\d+[.)])\s+/);
        const body = bullet ? line.slice(bullet[0].length) : line;
        const keptSentences: string[] = [];
        for (const sentence of splitSentences(body)) {
          // "Official PIR answer key (2021, issue 12) lists option C as the
          // correct answer." → the source keeps "(2021, issue 12)".
          const key = sentence.match(/^official (.*?answer key\s*\([^)]*\))/i);
          if (key) {
            const source = `${key[1]}`;
            const list = sections.get("source") ?? [[]];
            if (!list.flat().includes(source)) list[0].unshift(source);
            sections.set("source", list);
            continue;
          }
          const plain = sentence.replace(/\*\*/g, "");
          if (filler.some((f) => f.test(plain))) continue;
          if (section === "clues" && clueFiller.some((f) => f.test(plain))) {
            continue;
          }
          if (isDuplicate(sentence)) continue;
          if (section === "clues" && questionWords.size) {
            const w = words(sentence);
            let inQuestion = 0;
            for (const x of w) if (questionWords.has(x)) inQuestion++;
            const qNumbers = numbers(question);
            const allNumbers = [...numbers(sentence)]
              .every((x) => qNumbers.has(x));
            if (w.size && inQuestion / w.size >= 0.7 && allNumbers) continue;
          }
          keep(sentence);
          keptSentences.push(sentence);
        }
        if (!keptSentences.length) continue;
        const marker = bullet ? bullet[1] : "";
        out.push({
          text: (/^\d/.test(marker) ? marker + " " : "") +
            keptSentences.join(" "),
          block: false,
        });
      }
    }
    result.set(section, out);
  }

  // ---- write the parts in order.
  const parts: string[] = [];
  const clean = (text: string) => text
    .replace(/"([^"\n]{1,40})"(?=\s*:)/g, "$1")
    .replace(/(\d)\s*[x×]\s*(\d)/g, "$1 × $2")
    .replace(/\s+/g, " ")
    .trim();

  if (answerLine) {
    // Quiz-export leftovers: "... INCORRECT Correct "Answer": D".
    answerLine = answerLine
      .replace(/\s*\b(?:IN)?CORRECT\s+Correct\s+"?Answer"?:?\s*[A-H]\b\.?/g, "")
      .trim();
    const m = answerLine.replace(/\*\*/g, "")
      .match(/^correct answer:?\s*([A-H])[.)]?\s*(.*)$/i);
    parts.push(m ?
      `**Correct answer: ${m[1].toUpperCase()}.** ${clean(m[2])}`.trim() :
      `**${answerLine.replace(/\*\*/g, "")}**`);
  }
  const topic = result.get("topic") ?? [];
  const sourceText = norm((sections.get("source") ?? []).flat().join(" "));
  const topicText = topic.map((u) => u.text).join(" ");
  if (topicText && !sourceText.includes(norm(topicText))) {
    parts.push(`[i]${clean(topicText)}[/i]`);
  }

  const asBullets = (units: Unit[]) => units.flatMap((u) => {
    if (u.block) return [u.text];
    if (/^\d+[.)] /.test(u.text)) return [clean(u.text)];
    const sentences = splitSentences(u.text);
    return sentences.length >= 3 ?
      sentences.map((x) => `• ${clean(x)}`) : [`• ${clean(u.text)}`];
  });

  const section = (title: string, body: string[]) => {
    if (body.length) parts.push(`**${title}**\n${body.join("\n")}`);
  };

  // Explanation: the official text and anything else the explanation adds;
  // prose paragraphs become one sentence per bullet.
  const explanation = [...(result.get("official") ?? []),
    ...(result.get("explanation") ?? [])];
  const explanationLines: string[] = [];
  for (const unit of explanation) {
    if (unit.block) {
      explanationLines.push(unit.text);
      continue;
    }
    const sentences = splitSentences(unit.text);
    if (/^\d+[.)] /.test(unit.text)) {
      explanationLines.push(clean(unit.text));
    } else if (sentences.length >= 3) {
      explanationLines.push(...sentences.map((s) => `• ${clean(s)}`));
    } else {
      explanationLines.push(`• ${clean(unit.text)}`);
    }
  }
  section("Explanation", explanationLines);
  section("Calculation", (result.get("solution") ?? [])
    .map((u) => u.block ? u.text : clean(u.text).replace(/ x /g, " × ")));
  section("Key clues", asBullets(result.get("clues") ?? []));
  section("Reasoning", asBullets(result.get("reasoning") ?? []));

  const wrong: string[] = [];
  const saysWrong =
    /^Option ([A-H]) is (?:incorrect|wrong|not correct)(?:\s+because)?[,:]?\s*(.*)$/i;
  for (const unit of result.get("wrong") ?? []) {
    if (unit.block) {
      wrong.push(unit.text);
      continue;
    }
    const m = unit.text.match(optionLine);
    if (m && !saysWrong.test(unit.text)) {
      wrong.push(`• **${m[1]}.** ${clean(m[2].replace(/\*\*/g, ""))}`);
      continue;
    }
    // "Option A is incorrect because ... Option B is incorrect because ..."
    let line: string | null = null;
    for (const sentence of splitSentences(unit.text)) {
      const said = sentence.match(saysWrong);
      if (said) {
        if (line) wrong.push(line);
        const rest = said[2].replace(/^./, (c) => c.toUpperCase());
        line = `• **${said[1].toUpperCase()}.** ${clean(rest)}`;
      } else {
        line = line ? `${line} ${clean(sentence)}` : clean(sentence);
      }
    }
    if (line) wrong.push(line);
  }
  section("Why the other options are wrong", wrong);

  const facts: string[] = [];
  for (const unit of [...(result.get("core") ?? []),
    ...(result.get("pearls") ?? [])]) {
    if (unit.block) {
      facts.push(unit.text);
      continue;
    }
    const text = clean(unit.text);
    const label = text.match(/^([A-Z][\w /()-]{1,40}):\s+(.*)$/);
    facts.push(label ? `• **${label[1]}:** ${label[2]}` : `• ${text}`);
  }
  for (const unit of result.get("change") ?? []) {
    facts.push(`• **What would change the answer:** ${clean(unit.text)}`);
  }
  section("Key facts", facts);
  section("Source", (sections.get("source") ?? []).flat());

  return parts.join("\n\n").trim();
}
