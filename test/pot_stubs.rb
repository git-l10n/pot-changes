# Keep the job's external commands local, even when simulating a push.
module PotStubs
  def stub_git
    stub_command("git", <<~'BASH')
      case "$1" in
        ls-remote|clone) [[ $GIT_HTTP_LOW_SPEED_LIMIT == 1024 && $GIT_HTTP_LOW_SPEED_TIME == 60 ]] || exit 99 ;;
        *) [[ -z ${GIT_HTTP_LOW_SPEED_LIMIT+x}${GIT_HTTP_LOW_SPEED_TIME+x} ]] || exit 99 ;;
      esac
      fail_git () {
        if [[ $FAULT == "$1" ]]
        then
          if [[ $RECOVER == yes && $(grep -c "^git $2 .*owner/test" "$LOG") == 3 ]]; then return; fi
          if [[ $2 == clone ]]; then mkdir "$3"; touch "$3/partial"; fi
          printf '%s' "$GIT_ERROR" >&2
          exit "${GIT_RC:-128}"
        fi
      }
      case "$1" in
        commit)
          [[ -z ${PUSH_TOKEN+x} && -z ${LOGIN_NAME+x} && -z ${GIT_ASKPASS+x} ]] || exit 99
          test "$FAULT" != commit || exit 42 ;;
        ls-remote)
          case "$4" in
            "refs/heads/$BRANCH") repo=source ;;
            "refs/heads/pot/$BRANCH") repo=target ;;
            *) exit 98 ;;
          esac
          if test "$repo" = target
          then
            case "$FAULT" in
              recheck) if grep -q '^curl ' "$LOG"; then exit 128; fi ;;
              network) fail_git network ls-remote ;;
              short) printf 'abcd\t%s\n' "$4"; exit ;;
              wrong) printf '%s\trefs/heads/other\n' "$A"; exit ;;
              duplicate) printf '%s\t%s\n' "$A" "$4" "$A" "$4"; exit ;;
              malformed) printf '%s\t%s\n' "$A" "$4" abcd "refs/heads/archive/$4"; exit ;;
            esac
          fi
          exec "$GIT" ls-remote "$2" "file://$RUNNER_TEMP/$repo" "$4" ;;
        clone)
          case "${!#}" in
            git)
              repo=source
              test "$FAULT" != source-clone || exit 128
              if [[ $FAULT == tag ]]
              then
                "$GIT" -C "$RUNNER_TEMP/source" update-ref -d "refs/heads/$BRANCH"
              fi
              if test -n "$TARGET_AT_CLONE"
              then
                "$GIT" -C "$RUNNER_TEMP/target" update-ref "refs/heads/pot/$BRANCH" "$TARGET_AT_CLONE"
              fi
              if test -n "$MOVE_SOURCE"
              then
                "$GIT" -C "$RUNNER_TEMP/source" update-ref "refs/heads/$BRANCH" "$MOVE_SOURCE"
              fi ;;
            pot-changes) repo=target; fail_git clone clone pot-changes ;;
          esac
          exec "$GIT" clone "${@:2:$#-3}" "file://$RUNNER_TEMP/$repo" "${!#}" ;;
        push)
          test "$2" = "https://github.com/owner/test"
          test "$3" = "HEAD:refs/heads/pot/$BRANCH"
          test "$GIT_TERMINAL_PROMPT" = 0
          test -x "$GIT_ASKPASS"
          if grep -Fq "$PUSH_TOKEN" "$GIT_ASKPASS"; then exit 99; fi
          auth=$(printf 'url=%s\n\n' "$2" | "$GIT" credential fill)
          grep -qx "username=$LOGIN_NAME" <<<"$auth"
          grep -qx "password=$PUSH_TOKEN" <<<"$auth"
          if "$GIT_ASKPASS" "Password for 'https://other.example': "; then exit 99; fi
          test "$FAULT" != reject || exit 1
          "$GIT" push "$RUNNER_TEMP/target" "${!#}"
          test "$FAULT" != lost || exit 128
          exit 0 ;;
      esac
      exec "$GIT" "$@"
    BASH
  end

  def stub_download
    stub_command("curl", <<~'BASH')
      url=${!#}
      test "$*" = "-q -s --connect-timeout 10 --max-time 30 --retry 0 -o footprint.last -w %{http_code} $url"
      if [[ $RECOVER == yes && $(grep -Fc "$url" "$LOG") -ge 3 ]]; then FAULT=; fi
      oid=${url%/*}
      oid=${oid##*/}
      if test -n "$MOVE_TARGET"
      then
        "$GIT" -C "$RUNNER_TEMP/target" update-ref "refs/heads/pot/$BRANCH" "$MOVE_TARGET"
      fi
      case "$FAULT" in
        403|404|429|503) echo "$FAULT"; exit ;;
        missing-body) echo 200; exit ;;
        linked-body) ln -s footprint.remote footprint.last; echo 200; exit ;;
        fifo-body) mkfifo footprint.last; echo 200; exit ;;
        timeout) echo 'partial body' >footprint.last; echo 404; exit 28 ;;
      esac
      if [[ $url == */pot/"$BRANCH"/* ]]
      then
        printf '%s\trefs/heads/%s\n' "$A" "$BRANCH" >footprint.last
      elif ! "$GIT" -C "$RUNNER_TEMP/target" show "$oid:.latest-footprint" >footprint.last 2>/dev/null
      then
        echo 404; exit
      fi
      echo 200
    BASH
  end

  def stub_build
    stub_command("nproc", "echo 4")
    stub_command("make", <<~'BASH')
      if [[ $FAULT == concurrent ]]
      then
        "$GIT" -C "$RUNNER_TEMP/writer" push origin "HEAD:refs/heads/pot/$BRANCH"
      fi
      mkdir -p git/po git/Documentation/config
      if test "$FAULT" != docs; then touch git/Documentation/config/example.adoc; fi
      if test "$FAULT" = input; then exit 0; fi
      printf 'header\n\n' >git/po/git.pot
      cat git/message >>git/po/git.pot
    BASH
  end

  def stub_report_tools
    stub_command("msgcat", 'test "$FAULT" != msgcat || exit 3; cat "${!#}"')
    stub_command("git-po-helper", <<~'BASH')
      if test "$1" = version
      then
        echo "helper version"
        test "$FAULT" != version || exit 255
        exit 0
      fi
      test "$*" = 'check-po po/git.pot'
      printf '%s' "$DIAGNOSTIC" >&2
      if test "$FAULT" = signal; then kill -TERM $$; fi
      exit "${CHECK_RC:-0}"
    BASH
    stub_command("date", 'echo 2020-01-01')
  end
end
