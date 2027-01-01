# report.jq — the eval report, as markdown, from every test pull request with its results and saved
# matches: an array of {id, repo, pr, commit, planted, matches, results}. $pairs is the pairs of
# settings to compare, each [{review, model, effort}, {…}]; with none, every pre-review setting is
# compared with every pr-review one. report.sh runs it.

# Text from a run or a pull request, made unable to add a column, a link or markup.
def esc: tostring | gsub("[[:cntrl:]]+"; " ") | gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub("\\|"; "&#124;")
  | gsub("\\]\\("; "] (") | gsub("\\["; "\\[") | gsub("\\]"; "\\]");
def two: if . < 10 then "0\(.)" else "\(.)" end;
def money: if . == null then "-" else (. * 100 | round) as $c | "$\($c / 100 | floor).\($c % 100 | two)" end;
def minutes: if . == null then "-" else (. / 6000 | round) as $t | "\($t / 10 | floor).\($t % 10) min" end;
def percent: "\(. * 100 | round)%";
def mean: map(numbers) | if length == 0 then null else add / length end;
def row: "| " + join(" | ") + " |";
def table($head): ($head | row), ($head | map("---") | row), (.[] | row);

def setting: "\(.review | esc) \(.model | esc) \(.effort | esc)";
def version: "\(.gaffer.version | esc) (\(.gaffer.commit[0:7] | esc))";
def order: [(.gaffer.version | split(".") | map(tonumber? // 0)), .gaffer.commit, .setting.review, .setting.model, .setting.effort];
def counted: .strayModels == [];
# The runs of each version, commit and setting: a column of the report. Nothing pools two.
def columns: group_by(order) | map({gaffer: .[0].gaffer, setting: .[0].setting, runs: .});

def found_by($p): .id as $id | any($p.reports[]; .run == $id and .verdict == "confirmed");
def raised_by($p): .id as $id | any($p.reports[]; .run == $id);
# The posted review skips what is only ever rated minor or mechanical.
def looked_for($p): .setting.review != "pr-review" or ($p.reports | length) == 0
  or any($p.reports[]; .severity == "critical" or .severity == "major");
def runs_for: [.runs[] | select(counted)];
def cell($p):
  runs_for as $runs
  | if looked_for($p) | not then "not looked for"
    elif $runs == [] then "no counted runs"
    else ([$runs[] | select(found_by($p))] | length) as $found
      | ([$runs[] | select(raised_by($p))] | length) as $raised
      | "\($found)/\($runs | length)" + (if $raised > $found then ", raised, not confirmed in \($raised - $found)" else "" end)
    end;
def rate($p):
  runs_for as $runs
  | if looked_for($p) | not then "not looked for"
    elif $runs == [] then "no counted runs"
    else ([$runs[] | select(found_by($p))] | length) / ($runs | length)
    end;

def problems:
  . as $case
  | [.results[] as $r | $r.findings | to_entries[] | .key as $i | .value
     | {problem: $case.matches.matches["\($r.id)#\($i)"].problem, run: $r.id, at: $r.at, model: $r.setting.model,
        key: "\($r.id[0:8])#\($i)", severity, verdict, summary, file, line, withheld: (.withheld == true)}]
  | sort_by([.at, .run, .key]) as $reports
  | [($case.planted // [])[] | "planted:\(.id)"] as $listed
  | ($listed + (([$reports[].problem] | unique) - $listed | sort_by(ltrimstr("p") | tonumber? // 0))) as $ids
  | [$ids[] as $id
     | [$reports[] | select(.problem == $id)] as $own
     | first(($case.planted // [])[] | select("planted:\(.id)" == $id)) // null
     | . as $planted
     | ([$own[] | select(.withheld | not)] | sort_by(.verdict != "confirmed") | first) as $told
     | {id: $id, reports: $own, planted: ($planted.id // null),
        text: (if $planted then $planted.description | esc
               elif ($case.matches.withheld // [] | index($id)) or $told == null then "details withheld"
               else ($told.summary | esc) + (if $told.file then " (\($told.file | esc)\(if $told.line then ":\($told.line | esc)" else "" end))" else "" end)
               end),
        mark: ($case.matches.marks[$id] // "-")}];

def titled: "\(.id): \(.text)";

def compare($cols; $pairs):
  ($cols | group_by([.gaffer.version, .gaffer.commit])
   | map(. as $group
       | if $pairs == [] then
           $group[] | select(.setting.review == "pre-review") as $a | $group[] | select(.setting.review == "pr-review") as $b | [$a, $b]
         else
           $pairs[] as $pair | $group[] | select(.setting == $pair[0]) as $a | $group[] | select(.setting == $pair[1]) as $b | [$a, $b]
         end))
  ;

def case_section($pairs):
  . as $case
  | problems as $problems
  | (.results | sort_by(order) | columns) as $cols
  | compare($cols; $pairs) as $compared
  | "",
    "## \(.id): [\(.repo | esc)#\(.pr)](https://github.com/\(.repo | esc)/pull/\(.pr)) at \(.commit[0:7])",
    "",
    "### Runs",
    "",
    ([$cols[] | . as $c | [.runs[] | select(counted)] as $in
      | [($c | version), ($c.setting | setting), ($in | length), (($c.runs | length) - ($in | length)),
         ([$in[].costUsd] | mean | money), ([$in[].durationMs] | mean | minutes)] | map(tostring)]
     | table(["Gaffer", "Setting", "Runs counted", "Left out", "Average cost", "Average duration"])),
    "",
    "### How often each setting found each problem",
    "",
    (if $problems == [] then "No run reported a problem."
     else [$problems[] as $p | [($p | titled)] + [$cols[] | cell($p)]]
       | table(["Problem"] + [$cols[] | "\(version)<br>\(.setting | setting)"])
     end),
    "",
    "### Evidence",
    "",
    (if $problems == [] then "No run reported a problem."
     else [$problems[] | . as $p | .reports as $own
       | def runs_saying($v): [$own[] | select(.verdict == $v) | .run] | unique | length;
         [($p | titled), (if $p.planted then "yes" else "no" end), ([$own[].run] | unique | length),
          runs_saying("confirmed"), runs_saying("rejected"), runs_saying("unverified"),
          ([$own[].model | esc] | unique | join(", ") | if . == "" then "-" else . end),
          ($p.mark | esc), ([$own[].key] | join(" ") | if . == "" then "-" else . end)] | map(tostring)]
       | table(["Problem", "Planted", "Runs reporting it", "Confirmed", "Rejected", "Unverified", "Reported by", "Mark", "Findings"])
     end),
    "",
    "### Keeping both reviews, or one",
    "",
    "How often at least one run of A or one run of B would find each problem, from each setting's own rate.",
    (if $compared == [] or $problems == [] then "", "Nothing to compare: it takes results from two settings on one version of gaffer."
     else $compared[] | . as [$a, $b]
       | "",
         "A is \($a.setting | setting), B is \($b.setting | setting), on gaffer \($a | version).",
         "",
         ([$problems[] as $p | ($a | rate($p)) as $x | ($b | rate($p)) as $y
           | [($p | titled), ($x | if type == "number" then percent else . end), ($y | if type == "number" then percent else . end),
              (if ($x == "no counted runs") or ($y == "no counted runs") then "no counted runs"
               elif ($x | type) != "number" and ($y | type) != "number" then "not looked for"
               else 1 - (1 - ($x | numbers // 0)) * (1 - ($y | numbers // 0)) | percent
               end)]]
          | table(["Problem", "A alone", "B alone", "At least one of the two"]))
     end),
    ([$problems[] | select(.planted) | . as $p
      | select([$cols[] | runs_for[]] | length > 0)
      | select([$cols[] | runs_for[] | select(found_by($p))] == [])] as $missed
     | if any($problems[]; .planted) then
         "", "### Planted bugs no run found", "",
         (if $missed == [] then "None." else $missed[] | "- \(titled)" end)
       else empty end),
    ([.results[] | select(counted | not)] | sort_by([.at, .id]) as $stray
     | if $stray == [] then empty else
         "", "### Runs left out of the rates", "",
         "Part of each ran on a model that neither its setting nor the review calls for.", "",
         ([$stray[] | [.id[0:8], "\(version) \(.setting | setting)", (.strayModels | map(esc) | join(", ")), (.costUsd | money)]]
          | table(["Result", "Run", "Other models", "Cost"]))
       end);

"# Eval results",
"",
"<!-- Generated by evals/report.sh: edit the results and rebuild, never this file. -->",
"",
"How the eval works, how to read these tables and what they cannot show: [docs/evals.md](../docs/evals.md). A few runs show only large differences, and runs agreeing shows consistency, not truth.",
if . == [] then "", "No results recorded yet."
else
  "",
  "## Cost per run",
  "",
  "Over every test pull request each setting ran, so compare settings only where they ran the same ones.",
  "",
  ([.[].results[]] | sort_by(order) | columns
   | map(. as $c | [.runs[] | select(counted)] as $in
       | [($c | version), ($c.setting | setting), ($in | length), ([$in[].case] | unique | join(", ")),
          ([$in[].costUsd] | mean | money), ([$in[].durationMs] | mean | minutes)] | map(tostring))
   | table(["Gaffer", "Setting", "Runs counted", "Test pull requests", "Average cost", "Average duration"])),
  (.[] | case_section($pairs))
end
