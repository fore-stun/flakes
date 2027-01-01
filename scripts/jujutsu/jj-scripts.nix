{ lib
, coreutils
, findutils
, fzf
, gawk
, gh
, jujutsu
, moreutils
, tuicr
, writers

, NIX_FLAKE_TEMPLATE ? null
}:
let
  pname = "jj-scripts";
  version = "0.1.0";

  mkDefine = name: s: ''
    local ${name}
    ${lib.trim s} \
      | { read -r ${name} || : }

    if ! (( $#${name} )); then
      print -- "No ${name}" >&2
      return 5
    fi
  '';

  define = lib.mapAttrs mkDefine {
    TIP = ''
      ${lib.getExe jujutsu} bookmark list -r "heads(::@- & bookmarks())" -T "name ++ ':'" --no-pager --ignore-working-copy \
        | ${moreutils}/bin/ifne ${coreutils}/bin/cut -d ':' -f 1
    '';

    PR_NUMBER = ''
      ${lib.getExe gh} pr list -H ''${TIP?} --json number -q '.[0].number'
    '';
  };

  withPR = body: lib.indent ''
    ${define.TIP}

    ${lib.getExe gh} pr ${body}
  '';

  functions = {
    track-bookmarks = lib.indent ''
      zparseopts -D -E -F -- \
        u=OPT_upstream -upstream:=OPT_upstream \
        -remote:=ARG_remote

      typeset REMOTE="''${ARG_remote[2]:-origin}"
      if (( #OPT_upstream )); then
        REMOTE="upstream"
      fi

      ${lib.getExe jujutsu} bookmark list --ignore-working-copy -a \
        | ${lib.getExe gawk} \
          -v REMOTE="''${REMOTE?}" \
          -v FS=': ' \
          '$1 ~ ("^[^ ]+@" REMOTE "$") { print $1 }' \
        | ${moreutils}/bin/ifne ${lib.getExe fzf} --reverse --ansi --multi --delimiter='@' \
            --preview="${lib.getExe jujutsu} log -r '::{1}@{2}' --ignore-working-copy --color=always" \
        | ${moreutils}/bin/ifne ${coreutils}/bin/cut -d '@' -f 1 \
        | ${moreutils}/bin/ifne ${findutils}/bin/xargs ${lib.getExe jujutsu} bookmark track --remote="''${REMOTE?}"
    '';

    delete-bookmarks = lib.indent ''
      ${lib.getExe jujutsu} bookmark list --ignore-working-copy 2>/dev/null  \
        | ${lib.getExe gawk} '$0 ~ /^[^ ]/ && $1 ~ /:$/ { $1 = substr($1,0,length($1) - 1); print $1 }' \
        | ${moreutils}/bin/ifne ${lib.getExe fzf} --reverse --ansi --multi --preview="${lib.getExe jujutsu} log -r ::{} --ignore-working-copy --color=always" \
        | ${moreutils}/bin/ifne ${findutils}/bin/xargs -I {} ${lib.getExe jujutsu} bookmark delete {}
    '';

    op-restore = ''
        local OP_RESTORE_TEMPLATE
        read -r -d "" OP_RESTORE_TEMPLATE <<-'JJT' || :
      self.id().short() ++ "\n"
      JJT
        ${lib.getExe jujutsu} op log -T "''${OP_RESTORE_TEMPLATE}" --no-graph --ignore-working-copy 2>/dev/null \
          | ${lib.getExe fzf} --reverse --ansi --multi --preview-window="up" \
            --preview="${lib.getExe jujutsu} op show {} --ignore-working-copy --color=always" \
          | ${moreutils}/bin/ifne ${findutils}/bin/xargs -I {} ${lib.getExe jujutsu} op restore {}
    '';

    evolog-check = ''
        local REVSET="''${1?Revset}"
        local EVOLOG_TAB
        read -r -d "" EVOLOG_TAB <<-'JJT' || :
      separate("\t"
        , commit.change_id().short()
        , commit.commit_id().short()
        , if(commit.conflict(), "conflict", "")
        , commit.bookmarks().join("\t")
        ) ++ "\n"
      JJT

        ${lib.getExe jujutsu} evolog -T "''${EVOLOG_TAB}" -r "''${REVSET}" --no-graph --ignore-working-copy 2>/dev/null \
          | ${lib.getExe fzf} --reverse --ansi --multi --preview-window="up" \
            --preview="${lib.getExe jujutsu} show -r {2} --color=always --ignore-working-copy" \
          | ${moreutils}/bin/ifne ${coreutils}/bin/cut -f2 \
          | ${moreutils}/bin/ifne ${findutils}/bin/xargs  -I {} ${lib.getExe jujutsu} show -r {} --ignore-working-copy
    '';

    noblame = ''
        zparseopts -D -E -F -- \
          i=OPT_interactive

        local HEADLINE="''${1?Commit headline}"

        if [[ "$#HEADLINE" -ge 41 ]]; then
          print -- "Commit headline too long" >&2
          return 41
        fi

        local IGNORE_BLAME_TEMPLATE
        local BP_NOBLAME
        local BP_IGNOREHEAD

        read -r -d "" IGNORE_BLAME_TEMPLATE <<-'JJT' || :
      concat( "# " , description.first_line() , "\n"
        , "# " , change_id , "\n"
        , commit_id , "\n"
        )
      JJT

        read -r -d "" BP_NOBLAME <<- 'NOBLAME' || :
      If this commit appears in your `git blame`, you need to run the
      following to configure the `.git-blame-ignore-revs` file.

      ```
      git config blame.ignoreRevsFile .git-blame-ignore-revs
      ```

      If you have done that, then please replace the erroneous commit in that
      file with the hash of this commit.
      NOBLAME

        read -r -d "" BP_IGNOREHEAD <<- 'IGNOREHEAD' || :
      Run the following to ignore the HEAD commit

      ```
      git show --no-patch --format="%n# %s%n%H" >> .git-blame-ignore-revs
      ```
      IGNOREHEAD

        ${lib.getExe jujutsu} desc --stdin <<- NOBLAME
      ''${HEADLINE}

      ''${BP_NOBLAME}
      NOBLAME

        if (( #OPT_interactive )); then
          ${lib.getExe jujutsu} split
          ${lib.getExe jujutsu} new -r @-
        else
          ${lib.getExe jujutsu} new
        fi

        print -l -- "" >> .git-blame-ignore-revs
        ${lib.getExe jujutsu} log --no-graph --no-pager \
          --template "''${IGNORE_BLAME_TEMPLATE}" \
          -r @- >> .git-blame-ignore-revs

        ${lib.getExe jujutsu} desc --stdin <<- IGNOREHEAD
      Ignore ‘''${HEADLINE}’

      ''${BP_IGNOREHEAD}
      IGNOREHEAD

        ${lib.getExe jujutsu} new
    '';

    gh-pr = withPR ''"''${1?Command}" "''${TIP}" "$@[2,-1]"'';

    gh-pr-merge = withPR ''
      merge -m "''${TIP}" \
        && ${lib.getExe jujutsu} bookmark delete "''${TIP}" \
        && ${lib.getExe jujutsu} git fetch \
        && ${lib.getExe jujutsu} rebase -r "at_operation(@-,trunk()):: ~ ::trunk()" -d "trunk()"  \
        && ${lib.getExe jujutsu} git push --tracked --deleted \
        && ${lib.getExe jujutsu} new "trunk()"
    '';

    gh-pr-checks = withPR ''checks --watch --fail-fast "''${TIP}"'';

    gh-pr-create = ''
        local BOOKMARK_TEMPLATE
        local CURRENT_BOOKMARK

        read -r BOOKMARK_TEMPLATE <<-'JJT' || :
      if(remote, "", name)
      JJT

        ${lib.getExe jujutsu} bookmark list -r "@-" -T "''${BOOKMARK_TEMPLATE}" --no-pager \
          | { read -r CURRENT_BOOKMARK || : }

        if (( #CURRENT_BOOKMARK )); then
          ${lib.getExe jujutsu} git push -b "''${CURRENT_BOOKMARK}"
        else
          ${lib.getExe jujutsu} git push -c "@-"
          ${lib.getExe jujutsu} bookmark list -r "@-" -T "''${BOOKMARK_TEMPLATE}" --no-pager \
            | { read -r CURRENT_BOOKMARK || : }
        fi

        ${lib.getExe gh} pr create -H "''${CURRENT_BOOKMARK}" "$@"
    '';

    gh-pr-edit = withPR ''edit "''${TIP}"'';

    gh-pr-view = withPR ''view --web "''${TIP}"'';

    gh-pr-ready = withPR ''ready "''${TIP}"'';

    merge-trunk = lib.indent ''
      zparseopts -D -E -F -- \
        d:=ARG_destination

      local DESTINATION="''${ARG_destination[2]:-trunk()}"

      local BRANCH="''${1?Branch name}"
      ${lib.getExe jujutsu} bookmark delete "@-" 2>/dev/null || :
      ${lib.getExe jujutsu} new "''${DESTINATION}" "@-" -m "Merge branch ''\'''${BRANCH}'" \
        && ${lib.getExe jujutsu} new \
        && ${lib.getExe jujutsu} bookmark move --from "heads(::@- & bookmarks())" --to "@-"
    '';

    gh-init = lib.indent ''
      zparseopts -D -E -F \
        -owner:=ARG_owner o:=ARG_owner \
        -dry-run=OPT_dry_run n=OPT_dry_run

      local CWD
      pwd | { read -r -d "" CWD || : }
      local DEFAULT_OWNER
      if (( #DEFAULT_ORGANIZATION )); then
        for i in "''${(s:/:)CWD}"; do
          if [[ "$i" = "''${DEFAULT_ORGANIZATION?}" ]]; then
            DEFAULT_OWNER="''${GITHUB_DEFAULT_ORGANIZATION?GITHUB_DEFAULT_ORGANIZATION}"
          fi
        done
      fi

      local DIRECTORY="''${1?directory}"
      local REPO="''${2:-''${DIRECTORY}}"
      local OWNER="''${ARG_owner[2]:-''${DEFAULT_OWNER?}}"

      local NIX_FLAKE_TEMPLATE=${lib.escapeShellArg (if NIX_FLAKE_TEMPLATE == null then "" else NIX_FLAKE_TEMPLATE)}

      if ! (( #OWNER )); then
        print -- "Supply an owner (-o)" >&2
        return 3
      fi

      if (( $#OPT_dry_run )); then
        print -- "Creating ''${OWNER}/''${REPO}" >&2
        return 0
      fi

      local REPLY
      read -q "REPLY?Create ''${OWNER}/''${REPO}? (y/N)"

      if [[ "$REPLY" != "y" ]]; then
        return 0
      fi

      mkdir -p "''${DIRECTORY}"
      cd "''${DIRECTORY}"
      ${lib.getExe jujutsu} git init --colocate
      ${lib.getExe jujutsu} cm "Start repo"
      ${lib.getExe jujutsu} bookmark create main -r @-

      { ${lib.getExe gh} repo create "''${OWNER}/''${REPO}" --push --private --source=. || : }
      ${lib.getExe jujutsu} bookmark track --remote=origin main
      ${lib.getExe jujutsu} put

      if (( #NIX_FLAKE_TEMPLATE )); then
        local -a msg=(
          "Run the following:"
          "nix flake init -t ''${(qq)NIX_FLAKE_TEMPLATE}"
        )

        print -l -- "''${(@)msg}" >&2
      fi
    '';

    tuicr = lib.indent ''
      ${define.TIP}
      ${define.PR_NUMBER}

      print -- "Loading PR ''${PR_NUMBER?}…" >&2

      ${lib.getExe tuicr} pr ''${PR_NUMBER?} ''${@}
    '';
  };

  wrapFunctions =
    let
      f = name: inner:
        let fname = "_jj_${lib.replaceStrings ["-"] ["_"] name}";
        in ''
          renamed[${name}]="${fname}"
          ${fname}() {
          ${inner}
          }
        '';
    in
    lib.flip lib.pipe [
      (lib.mapAttrsToList f)
      (lib.concatStringsSep "\n\n")
    ];

  script = writers.writeZshBin "${pname}" ''
    typeset -A renamed

    ${wrapFunctions functions}
    function help() {
      echo "${pname} functions:"
      echo "> ''${(@)subcommands}"
    }

    local -a subcommands
    subcommands=(''${(k)functions:#_*} ''${(k)renamed})

    if [ $# -ge 1 ] && grep -q "$1" <<< "''${(@)subcommands}"
    then
      "''${renamed[(e)$1]:-$1}" "$@[2,-1]"
      exit 0
    else
      echo "Not a ${pname} sub-command: $1" >&2
      exit 2
    fi
  '';


in
lib.fix (this:
let
  mkAlias = n: _: [ "util" "exec" "--" "${lib.getExe this}" "${n}" ];
in
lib.standalone {
  inherit version script;
  passthru = {
    aliases = lib.mapAttrs mkAlias functions;
  };
})
