type subcommand = {
  name: string,
  summary: string,
  run: array<string> => promise<unit>,
}

type command =
  | Help
  | Missing
  | Unknown(string)
  | Run(subcommand, array<string>)

let parse = (subcommands, argv) =>
  switch argv[0] {
  | None => Missing
  | Some("-h" | "--help" | "help") => Help
  | Some(name) =>
    let words = s => s.name->String.split(" ")
    let matches = s => words(s)->Array.everyWithIndex((w, i) => argv[i] == Some(w))
    // The longest wins, so `health aggregate` isn't `health` given an argument.
    let longest = (a, b) => Int.compare(words(b)->Array.length, words(a)->Array.length)
    switch subcommands->Array.filter(matches)->Array.toSorted(longest)->Array.get(0) {
    | Some(s) => Run(s, argv->Array.slice(~start=words(s)->Array.length))
    | None => Unknown(name)
    }
  }

let usage = subcommands => {
  let lines = subcommands->Array.map(s => `  ${s.name}  ${s.summary}`)
  ["Usage: unmango-ci <subcommand> [args...]", "", "Subcommands:", ...lines]->Array.join("\n")
}

let parseRepo = (full): Github.repo =>
  switch full->String.split("/") {
  | [owner, repo] if owner != "" && repo != "" => {owner, repo}
  | _ => JsError.throwWithMessage(`not owner/repo: ${full}`)
  }
