import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
import {test} from "node:test"

const workflow = readFileSync(new URL("../workflows/pr-reviewers.yml", import.meta.url), "utf8")

// The github-script body is the last block of the workflow.
const marker = "          script: |\n"
assert.ok(workflow.includes(marker))
const script = workflow
  .slice(workflow.indexOf(marker) + marker.length)
  .replace(/^ {12}/gm, "")
const AsyncFunction = (async () => {}).constructor
const runScript = new AsyncFunction("github", "context", "core", script)

const footer = (score) =>
  [
    "<!-- argus-review:start -->",
    `<h2>Argus · Confidence Score: 🟢 ${score}/5 · abcdef1<a href="https://example.com">x</a></h2>`,
    "<!-- argus-review:end -->",
  ].join("\n")
const argusReview = {user: {login: "ravion-argus[bot]"}, state: "COMMENTED"}
const thread = (isResolved, ...logins) => ({
  isResolved,
  comments: {nodes: logins.map((login) => ({body: "", author: {login}}))},
})

// Runs the script for one PR and returns the reviewers it requested.
async function run({
  pr = {},
  reviews = [argusReview],
  threads = [],
  authors = ["plrs-sh[bot]", "octocat"],
  sweep = false,
} = {}) {
  const pullRequest = {
    number: 1,
    state: "open",
    draft: false,
    user: {login: "plrs-sh[bot]"},
    body: footer(5),
    created_at: new Date().toISOString(),
    requested_reviewers: [],
    ...pr,
  }
  const requested = []
  const pulls = {
    get: async () => ({data: pullRequest}),
    list: "list",
    listReviews: "listReviews",
    requestReviewers: async ({reviewers}) => requested.push(...reviewers),
  }
  const github = {
    rest: {pulls},
    paginate: async (route) => (route === "list" ? [pullRequest] : reviews),
    graphql: async (query) => ({
      repository: {
        pullRequest: query.includes("reviewThreads")
          ? {reviewThreads: {nodes: threads, pageInfo: {hasNextPage: false}}}
          : {
              commits: {
                nodes: [{commit: {authors: {nodes: authors.map((login) => ({user: {login}}))}}}],
              },
            },
      },
    }),
  }
  const core = {
    info() {},
    error(message) {
      throw new Error(message)
    },
    setFailed(message) {
      throw new Error(message)
    },
  }
  const context = {
    repo: {owner: "ravionhq", repo: "modules"},
    payload: sweep ? {} : {pull_request: {number: 1}},
  }
  await runScript(github, context, core)
  return requested
}

test("does not use pull_request_target, which GitHub blocks on public repositories", () => {
  assert.doesNotMatch(workflow, /^ {2}pull_request_target:/m)
  assert.match(workflow, /^ {2}pull_request:/m)
})

test("every agent the script handles also passes the job condition", () => {
  const condition = workflow.slice(workflow.indexOf("    if:"), workflow.indexOf("    permissions:"))
  for (const login of ["devin-ai-integration[bot]", "tembo[bot]", "plrs-sh[bot]"]) {
    assert.ok(condition.includes(`"${login}"`), login)
    assert.ok(script.includes(`["${login}"`), login)
  }
})

test("requests the Polaris session's requester once Argus is confident", async () => {
  assert.deepEqual(await run(), ["octocat"])
  assert.deepEqual(await run({pr: {body: footer(4)}}), ["octocat"])
})

test("never picks a coding agent's co-author account", async () => {
  assert.deepEqual(await run({authors: ["plrs-sh[bot]", "claude", "octocat"]}), ["octocat"])
  assert.deepEqual(await run({authors: ["plrs-sh[bot]", "claude"]}), ["flybayer"])
})

test("prefers a requester named in the description", async () => {
  for (const line of ["Requested by: @hubot", "Requested by **[@hubot](https://github.com/hubot)**"]) {
    assert.deepEqual(await run({pr: {body: `${line}\n\n${footer(5)}`}}), ["hubot"])
  }
})

test("waits for Argus's first review, except in the sweep of older PRs", async () => {
  const pr = {body: "No review yet"}
  assert.deepEqual(await run({pr, reviews: []}), [])
  assert.deepEqual(await run({pr, reviews: [], sweep: true}), [])
  const old = {...pr, created_at: "2025-01-01T00:00:00Z"}
  assert.deepEqual(await run({pr: old, reviews: [], sweep: true}), ["octocat"])
})

test("does not request review below 4/5, even in the sweep", async () => {
  const created_at = "2025-01-01T00:00:00Z"
  assert.deepEqual(await run({pr: {body: footer(3)}}), [])
  assert.deepEqual(await run({pr: {body: footer(3), created_at}, sweep: true}), [])
})

test("waits for an incomplete review, but the sweep stops waiting after two hours", async () => {
  const body = footer(5).replace("</h2>", "</h2>\nArgus review incomplete")
  assert.deepEqual(await run({pr: {body}}), [])
  assert.deepEqual(await run({pr: {body}, sweep: true}), [])
  const created_at = "2025-01-01T00:00:00Z"
  assert.deepEqual(await run({pr: {body, created_at}, sweep: true}), ["octocat"])
})

test("waits until the agent answers or resolves Argus's threads", async () => {
  assert.deepEqual(await run({threads: [thread(false, "ravion-argus")]}), [])
  assert.deepEqual(await run({threads: [thread(false, "ravion-argus", "plrs-sh")]}), ["octocat"])
  assert.deepEqual(await run({threads: [thread(true, "ravion-argus")]}), ["octocat"])
})

test("skips people's PRs, drafts, and reviewers already asked or done", async () => {
  assert.deepEqual(await run({pr: {user: {login: "mabadir"}}}), [])
  assert.deepEqual(await run({pr: {draft: true}}), [])
  assert.deepEqual(await run({pr: {requested_reviewers: [{login: "OctoCat"}]}}), [])
  const reviews = [argusReview, {user: {login: "octocat"}, state: "APPROVED"}]
  assert.deepEqual(await run({reviews}), [])
})
