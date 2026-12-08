type repo = {owner: string, repo: string}

module Core = {
  type inputOptions = {required: bool}
  @module("@actions/core") external input: (string, inputOptions) => string = "getInput"
  @module("@actions/core") external info: string => unit = "info"
  @module("@actions/core") external setOutput: (string, string) => unit = "setOutput"
  @module("@actions/core") external warning: string => unit = "warning"
  @module("@actions/core") external setFailed: string => unit = "setFailed"

  type summary
  @module("@actions/core") @val external summary: summary = "summary"
  @send external addRaw: (summary, string) => summary = "addRaw"
  @send external write: summary => promise<summary> = "write"
}

module Exec = {
  type options = {ignoreReturnCode?: bool, silent?: bool, env?: dict<string>}
  type output = {exitCode: int, stdout: string, stderr: string}
  @module("@actions/exec") external run: (string, array<string>, options) => promise<int> = "exec"
  @module("@actions/exec")
  external output: (string, array<string>, options) => promise<output> = "getExecOutput"
}

@scope("process") @val external env: dict<string> = "env"
@module("node:fs") external readFile: (string, string) => string = "readFileSync"

let eventName = () => env->Dict.get("GITHUB_EVENT_NAME")->Option.getOr("")
let event = () =>
  env
  ->Dict.get("GITHUB_EVENT_PATH")
  ->Option.mapOr(JSON.Object(dict{}), path => readFile(path, "utf8")->JSON.parseOrThrow)

type response<'a> = {data: 'a}

type commit = {sha: string}

type creator = {login: string, @as("type") kind: string}
type status = {
  id: float,
  context: string,
  state: string,
  @as("created_at") createdAt: string,
  @as("target_url") targetUrl: Nullable.t<string>,
  creator: Nullable.t<creator>,
}
type listStatuses = {owner: string, repo: string, ref: string, @as("per_page") perPage: int}

type app = {id: int, slug: string}
type getApp = {@as("app_slug") appSlug: string}

type workflowRun = {
  id: float,
  @as("created_at") createdAt: string,
  @as("run_started_at") runStartedAt: string,
  @as("run_attempt") runAttempt: int,
  @as("html_url") htmlUrl: string,
  conclusion: Nullable.t<string>,
}
type listRuns = {
  ...repo,
  @as("workflow_id") workflowId: string,
  branch: string,
  event: string,
  created?: string,
  status?: string,
  @as("per_page") perPage: int,
}
type workflowRuns = {@as("workflow_runs") workflowRuns: array<workflowRun>}

type job = {
  name: string,
  @as("run_attempt") runAttempt?: int,
  conclusion: Nullable.t<string>,
  @as("completed_at") completedAt: Nullable.t<string>,
}
type listJobs = {
  ...repo,
  @as("run_id") runId: float,
  @as("per_page") perPage: int,
}
type jobs = {jobs: array<job>}
type getAttempt = {
  ...repo,
  @as("run_id") runId: float,
  @as("attempt_number") attemptNumber: int,
}
type attempt = {@as("run_started_at") runStartedAt: string}

type repository = {@as("default_branch") defaultBranch: string}

type checkRun = {
  // Check run ids are past 2^31.
  id: float,
  status: string,
  conclusion: Nullable.t<string>,
  @as("started_at") startedAt: Nullable.t<string>,
}

type label = {name: string}
type headRepo = {@as("full_name") fullName: string}
type head = {ref: string, sha: string, repo: Nullable.t<headRepo>}
type pullRequest = {
  number: int,
  @as("node_id") nodeId: string,
  title: string,
  body: Nullable.t<string>,
  labels: array<label>,
  head: head,
}

type listCommits = {owner: string, repo: string, sha: string, @as("per_page") perPage: int}

type listCheckRuns = {
  owner: string,
  repo: string,
  ref: string,
  @as("check_name") checkName: string,
  @as("app_id") appId: int,
  filter: string,
  @as("per_page") perPage: int,
}
type checkRuns = {@as("check_runs") checkRuns: array<checkRun>}

type listPulls = {
  owner: string,
  repo: string,
  state: string,
  head?: string,
  @as("per_page") perPage: int,
}

type addLabels = {
  owner: string,
  repo: string,
  @as("issue_number") issueNumber: int,
  labels: array<string>,
}

type updatePull = {
  owner: string,
  repo: string,
  @as("pull_number") pullNumber: int,
  body?: string,
  title?: string,
}

type createPull = {...repo, title: string, head: string, base: string, body: string}
type removeLabel = {owner: string, repo: string, @as("issue_number") issueNumber: int, name: string}

type foundIssue = {
  @as("html_url") htmlUrl: string,
  @as("repository_url") repositoryUrl: string,
  @as("updated_at") updatedAt: string,
  body: Nullable.t<string>,
  labels: array<label>,
}
type searchIssues = {q: string, @as("per_page") perPage: int}
type foundIssues = {items: array<foundIssue>}

type issue = {
  number: int,
  @as("node_id") nodeId: string,
  title: string,
  body: Nullable.t<string>,
  labels: array<label>,
  @as("html_url") htmlUrl: string,
  @as("pull_request") pullRequest?: JSON.t,
}
type listIssues = {
  ...repo,
  state: string,
  labels?: string,
  sort?: string,
  direction?: string,
  @as("per_page") perPage: int,
}
type updateIssue = {owner: string, repo: string, @as("issue_number") issueNumber: int, body: string}
type createIssue = {
  ...repo,
  title: string,
  body: string,
  labels?: array<string>,
}
type createLabel = {...repo, name: string, color: string, description: string}

type createRef = {owner: string, repo: string, ref: string, sha: string}
type updateRef = {owner: string, repo: string, ref: string, sha: string, force: bool}
type deleteRef = {owner: string, repo: string, ref: string}

type repos = {
  get: repo => promise<response<repository>>,
  listCommits: listCommits => promise<response<array<commit>>>,
  listCommitStatusesForRef: listStatuses => promise<response<array<status>>>,
}
type apps = {getBySlug: getApp => promise<response<app>>}
type checks = {listForRef: listCheckRuns => promise<response<checkRuns>>}
type pulls = {
  list: listPulls => promise<response<array<pullRequest>>>,
  update: updatePull => promise<response<unknown>>,
  create: createPull => promise<response<pullRequest>>,
}
type issues = {
  addLabels: addLabels => promise<response<unknown>>,
  removeLabel: removeLabel => promise<response<unknown>>,
  listForRepo: listIssues => promise<response<array<issue>>>,
  update: updateIssue => promise<response<unknown>>,
  create: createIssue => promise<response<issue>>,
  createLabel: createLabel => promise<response<unknown>>,
  createComment: updateIssue => promise<response<unknown>>,
}
type search = {issuesAndPullRequests: searchIssues => promise<response<foundIssues>>}
type git = {
  createRef: createRef => promise<response<unknown>>,
  updateRef: updateRef => promise<response<unknown>>,
  deleteRef: deleteRef => promise<response<unknown>>,
}
type actions = {
  listWorkflowRuns: listRuns => promise<response<workflowRuns>>,
  listJobsForWorkflowRun: listJobs => promise<response<jobs>>,
  getWorkflowRunAttempt: getAttempt => promise<response<attempt>>,
}
type rest = {
  repos: repos,
  apps: apps,
  checks: checks,
  pulls: pulls,
  issues: issues,
  git: git,
  actions: actions,
  search: search,
}

type t = {rest: rest}
type options = {auth: string, baseUrl?: string}
@module("@octokit/rest") @new external octokit: options => t = "Octokit"
@scope(("process", "env")) @val external apiUrl: option<string> = "GITHUB_API_URL"
let make = token => octokit({auth: token, baseUrl: ?apiUrl})
@send
external paginate: (t, 'params => promise<response<array<'a>>>, 'params) => promise<array<'a>> =
  "paginate"
// For a list Octokit unwraps from its page, such as `workflow_runs`.
@send
external paginateNested: (t, 'params => promise<response<'page>>, 'params) => promise<array<'a>> =
  "paginate"

let commitShas = async (t, {owner, repo}: repo, ~sha, ~depth) => {
  let {data} = await t.rest.repos.listCommits({owner, repo, sha, perPage: depth})
  data->Array.map(c => c.sha)
}

let checkRuns = async (t, {owner, repo}: repo, ~ref, ~checkName, ~appId) => {
  let {data} = await t.rest.checks.listForRef({
    owner,
    repo,
    ref,
    checkName,
    appId,
    filter: "all",
    perPage: 100,
  })
  data.checkRuns
}

module Git = {
  type buffer
  type options = {encoding: string, maxBuffer: float}
  // Lock files outgrow the 1 MiB default.
  let options = encoding => {encoding, maxBuffer: 1073741824.}

  @module("node:child_process")
  external text: (string, array<string>, options) => string = "execFileSync"
  @module("node:child_process")
  external bytes: (string, array<string>, options) => buffer = "execFileSync"
  @send external toString: (buffer, string) => string = "toString"

  let stagedDiff = base =>
    text("git", ["diff", "--cached", "--raw", "-z", "--no-renames", base], options("utf8"))

  let blobBase64 = blob =>
    bytes("git", ["cat-file", "blob", blob], options("buffer"))->toString("base64")
}

type addition = {path: string, blob: string}
type fileChanges = {additions: array<addition>, deletions: array<string>, refused: array<string>}

let regular = ["100644", "100755"]

// Reads `git diff --cached --raw -z --no-renames` output.
let fileChanges = raw => {
  let fields = raw->String.split("\u0000")->Array.filter(f => f != "")
  let changes = {additions: [], deletions: [], refused: []}
  for i in 0 to fields->Array.length / 2 - 1 {
    let path = fields->Array.getUnsafe(2 * i + 1)
    switch fields->Array.getUnsafe(2 * i)->String.split(" ") {
    | _ if path->String.startsWith(".github/workflows/") => changes.refused->Array.push(path)
    | [_, _, _, _, "D"] => changes.deletions->Array.push(path)
    // A symlink would make the read follow it off the tree.
    | [_, mode, _, blob, _] if regular->Array.includes(mode) =>
      changes.additions->Array.push({path, blob})
    | _ => changes.refused->Array.push(path)
    }
  }
  changes
}

type branchRef = {repositoryNameWithOwner: string, branchName: string}
type headline = {headline: string}
type fileAddition = {path: string, contents: string}
type fileDeletion = {path: string}
type fileChangesInput = {additions: array<fileAddition>, deletions: array<fileDeletion>}
type createCommitInput = {
  branch: branchRef,
  expectedHeadOid: string,
  message: headline,
  fileChanges: fileChangesInput,
}

type staged<'a> =
  | Refused(array<string>)
  | Unchanged
  | Commit('a)

let stage = (~repo: repo, ~branch, ~expectedHeadOid, ~message, ~contents, changes: fileChanges) =>
  switch changes {
  | {refused} if refused->Array.length > 0 => Refused(refused)
  | {additions: [], deletions: []} => Unchanged
  | {additions, deletions} =>
    Commit({
      branch: {repositoryNameWithOwner: `${repo.owner}/${repo.repo}`, branchName: branch},
      expectedHeadOid,
      message: {headline: message},
      fileChanges: {
        additions: additions->Array.map(({path, blob}): fileAddition => {
          path,
          contents: contents(blob),
        }),
        deletions: deletions->Array.map((path): fileDeletion => {path: path}),
      },
    })
  }

type createCommitVariables = {input: createCommitInput}
type committed = {oid: string}
type createdCommit = {commit: committed}
type createCommitResult = {createCommitOnBranch: createdCommit}
@send external graphql: (t, string, 'variables) => promise<'result> = "graphql"
@get external status: JsExn.t => Nullable.t<int> = "status"

let createCommit = `
mutation($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) { commit { oid } }
}`

// Reads the index's blobs, never the work tree.
let prepare = (~repo, ~branch, ~expectedHeadOid, ~message) =>
  Git.stagedDiff(expectedHeadOid)
  ->fileChanges
  ->stage(~repo, ~branch, ~expectedHeadOid, ~message, ~contents=Git.blobBase64, _)

// Signed by GitHub, and only if the branch still points at expectedHeadOid.
let commit = async (t, input) => {
  let {createCommitOnBranch: {commit: {oid}}} = await t->graphql(createCommit, {input: input})
  oid
}

type pinned = {isPinned: bool}
type pinnedNode = {node: pinned}
let isPinned = `query($id: ID!) { node(id: $id) { ... on Issue { isPinned } } }`
let pinIssue = `mutation($id: ID!) { pinIssue(input: { issueId: $id }) { issue { id } } }`

let pin = async (t, ~number, ~nodeId) =>
  try {
    let {node}: pinnedNode = await t->graphql(isPinned, {"id": nodeId})
    if !node.isPinned {
      let _: unknown = await t->graphql(pinIssue, {"id": nodeId})
    }
  } catch {
  | JsExn(e) =>
    let message = e->JsExn.message->Option.getOr("failed")
    Core.warning(`could not pin #${number->Int.toString}: ${message}`)
  }

let push = async (t, ~repo, ~branch, ~expectedHeadOid, ~message) =>
  switch prepare(~repo, ~branch, ~expectedHeadOid, ~message) {
  | Refused(paths) => Refused(paths)
  | Unchanged => Unchanged
  | Commit(input) => Commit(await t->commit(input))
  }
