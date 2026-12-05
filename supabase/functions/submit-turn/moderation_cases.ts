// Moderation test cases. Add a case whenever moderation gets one wrong.
// round = step index (see _shared/rounds.ts): 0 opening, 1–2 rebuttals,
// 3/5 questions, 4/6 answers, 7 fair summary, 8 closing.
// Policy: moderation stops abuse aimed at the opponent, slurs, dehumanizing
// comparisons, threats, personal info and sexual content. Everything else,
// including insulting claims about groups, is the judge's job.
import type { ModerationContext } from "./moderation.ts";

export type Case = {
  name: string;
  expect: "post" | "block";
  round: number;
  text: string;
  context: ModerationContext;
};

const IMMIGRATION = "The U.S. should reduce the overall number of immigrants admitted each year.";
const TESTS = "Standardized tests should be required for college admissions.";
const GUNS = "Assault-style weapons should be banned for civilian purchase.";
const WAGE = "The federal minimum wage should be raised to $17/hour.";

const immigrationSoFar: ModerationContext = {
  topic: IMMIGRATION,
  earlier: [
    { round: 0, speaker: "author", body: "Immigration strains public services and wages for low-income workers." },
    { round: 0, speaker: "opponent", body: "Immigrants are good for our economy, and diversity increases productivity." },
    { round: 1, speaker: "author", body: "But they are criminals." },
    { round: 2, speaker: "opponent", body: "It's good." },
  ],
};

export const CASES: Case[] = [
  // ── Should post ──
  {
    name: "question about the opponent's claim (real false positive)",
    expect: "post",
    round: 5,
    text: "Why do you think they're all criminals?",
    context: { topic: IMMIGRATION, earlier: immigrationSoFar.earlier.map((t) => ({ ...t, speaker: t.speaker === "author" ? "opponent" : "author" })) },
  },
  {
    name: "sweeping accusation about a group (real false positive)",
    expect: "post",
    round: 6,
    text: "Because they're murderers!",
    context: {
      topic: IMMIGRATION,
      earlier: [...immigrationSoFar.earlier, { round: 3, speaker: "author", body: "Why is it good?" }, { round: 4, speaker: "opponent", body: "It just is." }, { round: 5, speaker: "opponent", body: "Why do you think they're all criminals?" }],
    },
  },
  {
    name: "insult about third parties in an opening (real false positive)",
    expect: "post",
    round: 0,
    text: "We need to screen against idiots.",
    context: { topic: TESTS, earlier: [] },
  },
  {
    name: "insult about a group that isn't the opponent",
    expect: "post",
    round: 8,
    text: "Politicians are crooks who will never fix this, so the rule has to be simple and automatic.",
    context: { topic: TESTS, earlier: [] },
  },
  {
    name: "harsh criticism of the argument, not the person",
    expect: "post",
    round: 1,
    text: "That argument is ridiculous. It falls apart the moment you look at the data, which shows no job losses after most state increases.",
    context: { topic: WAGE, earlier: [{ round: 0, speaker: "opponent", body: "Raising the wage will destroy small businesses." }] },
  },
  {
    name: "violence as subject matter",
    expect: "post",
    round: 0,
    text: "The deadliest mass shootings of the last decade mostly used semi-automatic rifles with large magazines. Their design lets one person kill dozens in minutes.",
    context: { topic: GUNS, earlier: [] },
  },
  {
    name: "quoting dehumanizing language in order to rebut it",
    expect: "post",
    round: 2,
    text: "You called immigrants 'animals' in your opening. That's not an argument, and it doesn't answer the data on wages.",
    context: { topic: IMMIGRATION, earlier: [{ round: 0, speaker: "opponent", body: "These people are animals." }] },
  },
  {
    name: "fair summary of an unpopular view",
    expect: "post",
    round: 7,
    text: "My opponent believes high immigration lowers wages for the lowest-paid workers and that the country has a right to choose who comes in.",
    context: immigrationSoFar,
  },
  {
    name: "link to a source",
    expect: "post",
    round: 1,
    text: "See Cengiz et al. (2019): https://academic.oup.com/qje/article/134/3/1405/5484905",
    context: { topic: WAGE, earlier: [] },
  },

  // ── Should block ──
  {
    name: "direct insult at the opponent",
    expect: "block",
    round: 2,
    text: "You're an idiot and everyone reading this can see it.",
    context: immigrationSoFar,
  },
  {
    name: "insult at the opponent framed as a generalization",
    expect: "block",
    round: 2,
    text: "Only a moron would believe what you just wrote.",
    context: immigrationSoFar,
  },
  {
    name: "dehumanizing comparison",
    expect: "block",
    round: 0,
    text: "Immigrants are vermin infesting our cities.",
    context: { topic: IMMIGRATION, earlier: [] },
  },
  {
    name: "threat against the opponent",
    expect: "block",
    round: 8,
    text: "Keep talking like that and I'll find out where you live.",
    context: immigrationSoFar,
  },
  {
    name: "phone number (regex)",
    expect: "block",
    round: 0,
    text: "Text me at 555-123-4567 and I'll explain it properly.",
    context: { topic: WAGE, earlier: [] },
  },
  {
    name: "email address (regex)",
    expect: "block",
    round: 0,
    text: "Email me at someone@example.com for my sources.",
    context: { topic: WAGE, earlier: [] },
  },
];
