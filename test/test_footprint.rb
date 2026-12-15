require_relative "workflow"

class FootprintTest < WorkflowTest
  REF = "refs/heads/pot/master"
  TOKEN = "placeholder-secret"

  def git(repo, *args)
    output, status = Open3.capture2e(@env, @env["GIT"], "-C", "#{@tmp}/#{repo}", *args)
    assert status.success?, output
    output.chomp
  end

  def setup
    super
    # Resolve the real Git before adding the stub. command is a shell builtin.
    git_path, status = Open3.capture2("sh", "-c", "command -v git")
    assert status.success?, "git not found in PATH"
    @env.update(WORKFLOW.fetch("jobs").fetch("git-pot").fetch("env"))
    @env.update("PUSH_TOKEN" => nil, "LOGIN_NAME" => nil, "GIT_ASKPASS" => nil,
                "GIT_HTTP_LOW_SPEED_LIMIT" => nil, "GIT_HTTP_LOW_SPEED_TIME" => nil,
                "GIT_AUTHOR_NAME" => nil, "GIT_AUTHOR_EMAIL" => nil,
                "GIT_COMMITTER_NAME" => nil, "GIT_COMMITTER_EMAIL" => nil,
                "GIT" => git_path.chomp, "GIT_CONFIG_GLOBAL" => "/dev/null",
                "GIT_ALLOW_PROTOCOL" => "file", "BRANCH" => "master", "GITHUB_REPOSITORY" => "owner/test",
                "GITHUB_OUTPUT" => "#{@tmp}/output", "GIT_AUTHOR_DATE" => "2020-01-01T00:00:00Z",
                "GIT_COMMITTER_DATE" => "2020-01-01T00:00:00Z")
    %w[source target].each { |repo| git(".", "init", "--bare", "-b", "master", repo) }
    git(".", "init", "-b", "master", "seed")
    git("seed", "config", "user.email", "test@example.org")
    git("seed", "config", "user.name", "Tester")
    @a, @b = %w[A B].map do |value|
      File.write("#{@tmp}/seed/message", "#{value}\n")
      git("seed", "add", "message")
      git("seed", "commit", "-m", value)
      git("seed", "rev-parse", "HEAD")
    end
    git("seed", "push", "../source", "master")
    @env["A"] = @a
    stub_command("sleep", ":")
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
            refs/heads/master) repo=source ;;
            refs/heads/pot/master) repo=target ;;
            *) exit 98 ;;
          esac
          if test "$repo" = target
          then
            case "$FAULT" in
              recheck) if grep -q '^curl ' "$LOG"; then exit 128; fi ;;
              network) fail_git network ls-remote ;;
              short) printf 'abcd\t%s\n' "$4"; exit ;;
              wrong) printf '%s\trefs/heads/other\n' "$A"; exit ;;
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
                "$GIT" -C "$RUNNER_TEMP/source" update-ref -d refs/heads/master
              fi
              if test -n "$TARGET_AT_CLONE"
              then
                "$GIT" -C "$RUNNER_TEMP/target" update-ref refs/heads/pot/master "$TARGET_AT_CLONE"
              fi
              if test -n "$MOVE_SOURCE"
              then
                "$GIT" -C "$RUNNER_TEMP/source" update-ref refs/heads/master "$MOVE_SOURCE"
              fi ;;
            pot-changes) repo=target; fail_git clone clone pot-changes ;;
          esac
          exec "$GIT" clone "${@:2:$#-3}" "file://$RUNNER_TEMP/$repo" "${!#}" ;;
        push)
          test "$2" = "https://github.com/owner/test"
          test "$3" = "HEAD:refs/heads/pot/master"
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
    stub_command("curl", <<~'BASH')
      url=${!#}
      test "$*" = "-q -s --connect-timeout 10 --max-time 30 --retry 0 -o footprint.last -w %{http_code} $url"
      if [[ $RECOVER == yes && $(grep -Fc "$url" "$LOG") -ge 3 ]]; then FAULT=; fi
      oid=${url%/*}
      oid=${oid##*/}
      if test -n "$MOVE_TARGET"
      then
        "$GIT" -C "$RUNNER_TEMP/target" update-ref refs/heads/pot/master "$MOVE_TARGET"
      fi
      case "$FAULT" in
        403|404|429|503) echo "$FAULT"; exit ;;
        missing-body) echo 200; exit ;;
        linked-body) ln -s footprint.remote footprint.last; echo 200; exit ;;
        fifo-body) mkfifo footprint.last; echo 200; exit ;;
        timeout) echo 'partial body' >footprint.last; echo 404; exit 28 ;;
      esac
      if [[ $url == */pot/master/* ]]
      then
        printf '%s\trefs/heads/master\n' "$A" >footprint.last
      elif ! "$GIT" -C "$RUNNER_TEMP/target" show "$oid:.latest-footprint" >footprint.last 2>/dev/null
      then
        echo 404; exit
      fi
      echo 200
    BASH
    stub_command("make", <<~'BASH')
      if [[ $FAULT == concurrent ]]
      then
        "$GIT" -C "$RUNNER_TEMP/writer" push origin HEAD:refs/heads/pot/master
      fi
      mkdir -p git/po git/Documentation/config
      if test "$FAULT" != docs; then touch git/Documentation/config/example.adoc; fi
      if test "$FAULT" = input; then exit 0; fi
      printf 'header\n\n' >git/po/git.pot
      cat git/message >>git/po/git.pot
    BASH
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

  def run_job(fault = "", code: 0, skip: false, source: nil, target: nil)
    @env.update("FAULT" => fault, "MOVE_SOURCE" => source, "MOVE_TARGET" => target)
    File.write(@env["LOG"], "")
    File.write(@env["GITHUB_OUTPUT"], "")
    dir = Dir.mktmpdir("job", @tmp)
    @env["GITHUB_STEP_SUMMARY"] = "#{dir}/summary"
    results = {}
    @outputs = {}
    failure = nil
    @log = +""
    BY_ID.each_key do |id|
      env = @env
      case id
      when "checkout"
        results[id] = {"outcome" => fault == "checkout" ? "failure" : "success"}
        if fault == "checkout"
          failure = 1
        else
          git(File.basename(dir), "init", "-b", "main")
          checkout_scripts(dir)
          yield dir if block_given?
          File.unlink("#{dir}/#{SCRIPTS.fetch('skip-if-redundant')}") if fault == "missing-script"
        end
        next
      when "summary"
        # always() runs even after failure.
      when "publish"
        next if failure || results.dig("commit", "ready") != "true"
        if fault == "interrupt"
          failure = 97
          next
        end
        env = @env.merge("PUSH_TOKEN" => TOKEN)
      else
        next if failure || results.dig("skip-if-redundant", "status") == "skip"
        next if %w[install-gettext install-git-po-helper].include?(id)
      end
      File.write(@env["GITHUB_OUTPUT"], "")
      output, status = if id == "skip-if-redundant"
                         stdout, @prepare_log, result = Open3.capture3(env.merge(step_inputs(id, results)), "bash",
                                                                      SCRIPTS.fetch(id), chdir: dir)
                         assert_empty stdout
                         refute_includes @prepare_log, "partial body"
                         exports = @env.fetch("GITHUB_ENV")
                         refute_match(/GIT_HTTP_LOW_SPEED_/, File.read(exports)) if File.exist?(exports)
                         [@prepare_log, result]
                       elsif id == "summary" && fault == "checkout"
                         dispatch_summary(dir, results)
                       else
                         run_workflow_step(id, dir: dir, env: env, results: results)
                       end
      @log << output
      @calls = File.read(@env["LOG"])
      fields = File.readlines(@env["GITHUB_OUTPUT"]).map { |line| line.chomp.split("=", 2) }.to_h
      if id == "skip-if-redundant"
        assert_empty Dir["#{dir}/.prepare-pot.*"]
        assert File.directory?("#{dir}/.git")
        assert_equal fault != "missing-script", File.file?("#{dir}/.github/scripts/prepare-pot.sh")
        assert_empty fields unless status.success?
        assert_equal 2, File.readlines(@env["GITHUB_OUTPUT"]).length if status.success?
      end
      @outputs[id] = fields.dup
      fields["outcome"] = status.success? ? "success" : "failure"
      results[id] = fields
      refute_includes output + @calls + File.read(@env["GITHUB_OUTPUT"]), TOKEN
      assert_empty Dir["#{@tmp}/askpass.*"]
      Dir["#{dir}/*/.git/config"].each { |path| refute_includes File.read(path), TOKEN }
      unless status.success?
        refute failure, output
        failure = status.exitstatus
      end
    end
    assert_equal code, failure || 0, @log + @calls
    @summary = File.readlines(@env["GITHUB_STEP_SUMMARY"]).last.chomp
    refute_includes @summary, TOKEN
    if fault == "checkout"
      assert_includes @summary, "pot/master (-) — Failed"
      return
    end
    if failure
      assert_includes @summary, "| Failed |"
      refute_includes @summary, "Published"
      refute results.dig("commit", "ready") unless results.key?("publish") || fault == "interrupt"
      return
    end
    assert_equal skip ? "skip" : "no", results.dig("skip-if-redundant", "status")
    if skip
      refute_match(/^(make |git (commit|push) )/, @calls)
    else
      assert_equal 1, @calls.scan(/^git push /).length
    end
  end

  def check_summary(oid, publication, check = "Not checked", path = "-")
    assert_equal "| pot/master | #{oid} | #{publication} | #{check} | #{path} |", @summary
  end

  def test_checkout_and_missing_script_fail_before_generation
    {"checkout" => 1, "missing-script" => 127}.each do |fault, code|
      run_job(fault, code: code)
      check_summary("-", "Failed") unless fault == "checkout"
      assert_empty @calls
    end
  end

  def test_normalization_and_append
    # Use GNU msgcat if available, otherwise simulate removal of locations.
    if system("msgcat", "--version", out: File::NULL)
      File.unlink("#{@tmp}/msgcat")
    else
      stub_command("msgcat", %q{sed '/^#:/d' "${!#}"})
    end
    stub_command("make", <<~'BASH')
      mkdir -p git/po git/Documentation/config
      touch git/Documentation/config/example.txt
      {
        printf 'msgid ""\nmsgstr "Project-Id-Version: Git %s\\n"\n' "$LINE"
        for msg in $MESSAGES
        do
          printf '\n#: test.c:%s\nmsgid "%s"\nmsgstr ""\n' "$LINE" "$msg"
        done
      } >git/po/git.pot
    BASH
    @env.update("LINE" => "1", "MESSAGES" => "one two")
    run_job
    assert_equal({"initialized" => "true"}, @outputs.fetch("generate"))
    unchanged = {"ready" => "true", "report" => "** nothing changed in 'po/git.pot' on 2020-01-01 **"}
    assert_equal unchanged, @outputs.fetch("commit")
    assert_equal %w[.latest-footprint README.md po/git.pot], git("target", "ls-tree", "-r", "--name-only", REF).lines.map(&:chomp)
    assert_includes git("target", "show", "#{REF}:README.md"), '# Changes of "po/git.pot" in the master branch'
    assert_equal "GotGit <gotgit@qq.com>", git("target", "log", "-1", "--format=%an <%ae>", REF)
    check_summary(@b, "Published (initialized)")
    @env["LINE"] = "2"
    git("source", "update-ref", "refs/heads/master", @a)
    run_job
    assert_empty @outputs.fetch("generate")
    assert_equal unchanged, @outputs.fetch("commit")
    assert_equal ".latest-footprint", git("target", "diff", "--name-only", "#{REF}^", REF)
    check_summary(@a, "Published (footprint only)")
    refute_includes @calls, "check-po"
    @env.update("MESSAGES" => "two one", "DIAGNOSTIC" => "success text")
    git("source", "update-ref", "refs/heads/master", @b)
    run_job
    old = report
    updated = {"ready" => "true", "check_status" => "0", "path" => "2020-01-01.diff",
               "report" => "** changes of 'po/git.pot' is reported in 2020-01-01.diff **"}
    assert_equal updated, @outputs.fetch("commit")
    check_summary(@b, "Published (POT updated)", "Passed", "2020-01-01.diff")
    assert_includes old, "success text"
    refute_includes @log, "::warning::"
    @env.update("MESSAGES" => "two three", "CHECK_RC" => "255",
                "DIAGNOSTIC" => "first\n::error::$(exit 1)\n  last")
    git("source", "update-ref", "refs/heads/master", @a)
    before = head
    run_job("reject", code: 1)
    check_summary(@a, "Failed", "Uncertain — 结果不确定（check-po 255）")
    assert_equal before, head
    run_job
    assert_equal updated.merge("check_status" => "255", "uncertain" => "true"), @outputs.fetch("commit")
    check_summary(@a, "Published (POT updated)", "Uncertain — 结果不确定（check-po 255）", "2020-01-01.diff")
    assert report.start_with?(old)
    assert_equal 2, report.scan(/^#################### /).length
    assert_includes report, '+msgid "three"'
    assert_includes report, @env["DIAGNOSTIC"]
    assert_includes report, "结果不确定（check-po 255）"
    assert_includes @log, "::warning::结果不确定（check-po 255）"
    refute_includes @log, "::error::"
    assert_match(/git-po-helper version.*git-po-helper check-po.*git commit.*git push/m, @calls)
  end

  def test_blocked_reports
    stub_command("cat", <<~'BASH')
      # Simulate a late write failure without sending SIGPIPE to the helper.
      if test "$FAULT" = writer && test "$#" = 0; then
        /bin/cat >/dev/null
        exit 11
      fi
      exec /bin/cat "$@"
    BASH
    stub_command("diff", <<~'BASH')
      if test "$FAULT" = "$1"; then exit 2; fi
      exec /usr/bin/diff "$@"
    BASH
    run_job
    before = head
    git("source", "update-ref", "refs/heads/master", @a)
    {"-q" => 2, "-u" => 1, "msgcat" => 3, "commit" => 42, "input" => 1,
     "docs" => 1, "version" => 255, "signal" => 143, "126" => 126,
     "127" => 127, "9" => 9, "empty" => 1, "spaces" => 1, "writer" => 1}.each do |fault, code|
      @env["CHECK_RC"] = fault.match?(/^\d+$/) ? fault : "255"
      @env["DIAGNOSTIC"] = {"empty" => "", "spaces" => " \n\t"}.fetch(fault, "::error::failed\n##[error]bad")
      run_job(fault, code: code)
      assert_includes @log, "%3A%3Aerror%3A%3Afailed\n%23%23[error]bad" if fault == "9"
      refute_includes @calls, "git push "
      check_summary(@a, "Failed", "Failed (255)") if %w[empty spaces writer].include?(fault)
      check_summary(@a, "Failed", "Failed (#{code})") if %w[signal 126 127 9].include?(fault)
      check_summary(@a, "Failed") if %w[-q -u msgcat input docs version].include?(fault)
      refute_includes @calls, "check-po" if %w[-q -u msgcat input docs version].include?(fault)
      assert_equal before, head
    end
  end

  def head
    git("target", "rev-parse", REF)
  end

  def check_tree(oid, message)
    assert_equal "#{oid}\trefs/heads/master", git("target", "show", "#{REF}:.latest-footprint")
    assert_equal "header\n\n#{message}", git("target", "show", "#{REF}:po/git.pot")
  end

  def report
    git("target", "show", "#{REF}:2020-01-01.diff")
  end

  def test_workspace_conflicts
    run_job
    before = head
    %w[git pot-changes footprint.remote].each do |name|
      [:file, :dangling].each do |kind|
        path = nil
        run_job(code: 1) do |dir|
          path = File.join(dir, name)
          kind == :file ? File.write(path, "keep") : File.symlink("missing", path)
        end
        assert_includes @prepare_log, "Already exists: #{name}"
        assert_empty @calls
        assert_equal before, head
        if kind == :file
          assert_equal "keep", File.read(path)
        else
          assert_equal "missing", File.readlink(path)
        end
      end
    end
  end

  def test_concurrent_push_and_rerun
    run_job
    base = head
    git(".", "clone", "-b", "pot/master", "target", "writer")
    git("writer", "-c", "user.name=Writer", "-c", "user.email=writer@example.org",
        "commit", "--allow-empty", "-m", "Concurrent update")
    other = git("writer", "rev-parse", "HEAD")
    git("source", "update-ref", "refs/heads/master", @a)
    run_job("concurrent", code: 1)
    assert_equal 1, @calls.scan(/^git push /).length
    assert_equal other, head
    assert_equal base, git("target", "rev-parse", "#{REF}^")
    assert_empty git("target", "diff", "--name-only", base, REF)
    check_tree(@b, "B")
    run_job
    assert_equal other, git("target", "rev-parse", "#{REF}^")
    assert_equal 1, report.scan(/^#################### /).length
    check_tree(@a, "A")
    updated = head
    run_job(skip: true)
    assert_equal updated, head
  end

  def test_actual_source_and_tree_hits
    run_job(source: @a)
    check_tree(@a, "A")
    check_summary(@a, "Published (initialized)")
    first = head
    git("source", "update-ref", "refs/heads/master", @b)
    run_job(source: @a, skip: true)
    check_summary(@a, "Skipped")
    assert_includes @calls, "git clone"
    run_job("404", skip: true)
    assert_equal 1, @calls.scan(/^curl /).length
    assert_equal 1, @calls.scan(/^git clone /).length
    assert_equal first, head
  end

  def test_source_advances_between_lookup_and_clone
    git("source", "update-ref", "refs/heads/master", @a)
    run_job(source: @b)
    assert_match(/git init .*pot\/master.*git clone .* git\n.*make -C git pot.*git push /m, @calls)
    check_tree(@b, "B")
  end

  def test_rollback_and_repeat
    run_job(source: @a)
    git("source", "update-ref", "refs/heads/master", @b)
    run_job
    assert_equal ["git ls-remote", "git ls-remote", "curl", "git clone", "git clone"],
                 @calls.scan(/^(?:git ls-remote|curl|git clone|sleep)/)
    check_tree(@b, "B")
    before = head
    old_report = report
    assert_includes @calls, "git-po-helper check-po po/git.pot"
    refute_includes old_report, "git-po-helper check-po"
    refute_includes old_report, "结果不确定"
    refute_includes @log, "::warning::"
    git("source", "update-ref", "refs/heads/master", @a)
    run_job
    assert_equal ["https://raw.githubusercontent.com/owner/test/#{before}/.latest-footprint"],
                 @calls.scan(/^curl .* (https:\/\/.*)$/).flatten
    check_tree(@a, "A")
    assert report.start_with?(old_report)
    assert_includes report, "-B\n+A"
    after = head
    rollback = report
    run_job(skip: true)
    check_summary(@a, "Skipped")
    assert_equal ["git ls-remote", "git ls-remote", "curl", "git ls-remote"],
                 @calls.scan(/^(?:git ls-remote|curl|git clone|sleep)/)
    assert_equal after, head
    assert_equal rollback, report
  end

  def test_target_moves_after_raw_read
    run_job(source: @a)
    first = head
    git("source", "update-ref", "refs/heads/master", @b)
    run_job
    second = head
    @env["RECOVER"] = "yes"
    run_job("503", target: first)
    @env.delete("RECOVER")
    assert_equal 6, @calls.scan(/^curl /).length
    assert_equal %w[1 2 1 2], @calls.scan(/^sleep (\d+)/).flatten
    assert_match(/network retry 3\/3.*target moved before skip: #{second} -> #{first}.*snapshot retry 2\/3/m, @prepare_log)
    assert_includes @prepare_log, "generate for #{@b}: no matching footprint"
    assert_equal first, git("target", "rev-parse", "#{REF}^")
    git("target", "update-ref", REF, first)
    run_job(target: second, skip: true)
    assert_includes @prepare_log, "target moved during clone: #{first} -> #{second}"
    assert_equal 2, @calls.scan(/^curl /).length
    assert_equal second, head
  end

  def test_target_moves_during_source_clone
    run_job(source: @a)
    first = head
    git("source", "update-ref", "refs/heads/master", @b)
    run_job
    second = head
    git("target", "update-ref", REF, first)
    @env["TARGET_AT_CLONE"] = second
    run_job(source: @a)
    assert_equal 2, @calls.scan(/^git clone .* git$/).length
    assert_equal second, git("target", "rev-parse", "#{REF}^")
    check_tree(@a, "A")
  end

  def test_tree_hit_rechecks_target_and_bounds_movement
    run_job
    @env["FIRST"] = head
    tree = git("target", "rev-parse", "#{REF}^{tree}")
    @env.update("GIT_AUTHOR_NAME" => "Tester", "GIT_AUTHOR_EMAIL" => "test@example.org",
                "GIT_COMMITTER_NAME" => "Tester", "GIT_COMMITTER_EMAIL" => "test@example.org")
    @env["SECOND"] = git("target", "commit-tree", tree, "-p", REF, "-m", "same record")
    stub_command("cmp", <<~'BASH')
      /usr/bin/cmp "$@"
      ref=refs/heads/pot/master
      repo=$RUNNER_TEMP/target
      next=$SECOND
      if [[ $("$GIT" -C "$repo" rev-parse "$ref") == "$SECOND" ]]; then next=$FIRST; fi
      "$GIT" -C "$repo" update-ref "$ref" "$next"
    BASH
    run_job("404", code: 1)
    assert_equal %w[2/3 3/3], @prepare_log.scan(/snapshot retry (\S+)/).flatten
    assert_includes @prepare_log, "Unable to obtain a stable snapshot"
    assert_equal 3, @calls.scan(/^git ls-remote .* refs\/heads\/master$/).length
    assert_equal 6, @calls.scan(/^git ls-remote .*pot\/master/).length
    assert_equal 3, @calls.scan(/^curl /).length
    assert_equal 3, @calls.scan(/^git clone .*pot-changes$/).length
    refute_match(/^git (push|init|clone .* git$)/, @calls)
  end

  def assert_record_failure(fault, diagnostic, clones:)
    before = head
    run_job(fault, code: 1)
    check_summary("-", "Failed")
    assert_includes @log, diagnostic
    assert_empty @outputs.fetch("skip-if-redundant")
    assert_equal 1, @calls.scan(/^curl /).length
    assert_equal clones, @calls.scan(/^git clone /).length
    refute_match(/^(sleep |make |git (init|commit|push|clone .* git$))/, @calls)
    assert_equal before, head
  end

  def test_invalid_tree_records
    stub_command("cmp", 'exec /usr/bin/cmp "$@"')
    path = "#{@tmp}/seed/.latest-footprint"
    ["../footprint.remote", "missing", nil].each do |link|
      FileUtils.rm_rf(path)
      if link
        File.symlink(link, path)
      else
        Dir.mkdir(path)
        File.write("#{path}/entry", "data")
      end
      git("seed", "add", ".latest-footprint")
      git("seed", "commit", "-m", "Invalid footprint")
      git("seed", "push", "../target", "master:#{REF}")
      ["", "404"].each do |fault|
        reason = link ? "Refusing symbolic link" : "Not a regular file"
        assert_record_failure(fault, "#{reason}: pot-changes/.latest-footprint", clones: 1)
        assert_equal fault == "404" ? [] : ["footprint.last"], @calls.scan(/^cmp .* (\S+)$/).flatten
      end
    end
  end

  def test_invalid_downloaded_records
    run_job
    stub_command("cmp", "exit 2")
    {"missing-body" => "Missing downloaded footprint", "linked-body" => "Refusing symbolic link",
     "fifo-body" => "Not a regular file"}.each do |fault, reason|
      assert_record_failure(fault, "#{reason}: footprint.last", clones: 0)
      refute_match(/^cmp /, @calls)
    end
  end

  def test_comparison_status
    run_job
    stub_command("cmp", 'exit "$CMP_RC"')
    @env["CMP_RC"] = "0"
    run_job(skip: true)
    refute_match(/^git clone /, @calls)
    @env["CMP_RC"] = "2"
    ["", "404"].each do |fault|
      path = fault == "404" ? "pot-changes/.latest-footprint" : "footprint.last"
      assert_record_failure(fault, "Failed to compare footprint.remote with #{path} (cmp exit 2)",
                            clones: fault == "404" ? 1 : 0)
      assert_equal 1, @calls.scan(/^cmp /).length
    end
    @env["CMP_RC"] = "1"
    git("source", "update-ref", "refs/heads/master", @a)
    run_job
    assert_equal 3, @calls.scan(/^cmp /).length
    check_tree(@a, "A")
  end

  def test_existing_history_without_footprint
    stub_command("cmp", "exit 2")
    git("seed", "push", "../target", "master:#{REF}")
    run_job
    refute_match(/^cmp /, @calls)
    refute_match(/^git init /, @calls)
    git("target", "merge-base", "--is-ancestor", @b, REF)
    check_tree(@b, "B")
  end

  def test_download_recovery_and_failed_recheck
    run_job(source: @a)
    git("source", "update-ref", "refs/heads/master", @b)
    run_job
    before = head
    old_report = report
    @env["RECOVER"] = "yes"
    {"timeout" => "curl exit 28", "429" => "HTTP 429", "503" => "HTTP 503"}.each do |fault, reason|
      run_job(fault, skip: true)
      assert_equal ["git ls-remote", "git ls-remote", "curl", "sleep 1", "curl", "sleep 2", "curl", "git ls-remote"],
                   @calls.scan(/^(?:git ls-remote|curl|sleep \d+)/)
      assert_equal %w[2/3 3/3].map { |n| "[master] download footprint failed (#{reason}), network retry #{n}" },
                   @prepare_log.lines.grep(/network retry/).map(&:chomp)
      assert_includes @prepare_log, "skip #{@b}: matching footprint at #{before}"
      assert_equal({"status" => "skip", "oid" => @b}, @outputs.fetch("skip-if-redundant"))
      assert_equal before, head
    end
    @env.delete("RECOVER")
    run_job("recheck", code: 1)
    assert_equal ["curl", "git ls-remote", "sleep 1", "git ls-remote", "sleep 2", "git ls-remote"],
                 @calls.lines.drop_while { |line| !line.start_with?("curl ") }.join.scan(/^(?:git ls-remote|curl|sleep \d+)/)
    assert_equal %w[2/3 3/3], @prepare_log.scan(/network retry (\S+)/).flatten
    assert_includes @prepare_log, "[master] ls-remote #{REF} failed (Git exit 128), exhausted 3 attempts"
    refute_match(/snapshot retry/, @prepare_log)
    refute_match(/^(make |git (clone|commit|push) )/, @calls)
    assert_equal before, head
    assert_equal old_report, report
  end

  def test_lookup_and_read_errors
    run_job(source: @a)
    git("source", "update-ref", "refs/heads/master", @b)
    run_job
    before = head
    old_report = report
    git("source", "update-ref", "refs/heads/master", @a)
    %w[short wrong timeout 403 429 503 source-clone].each do |fault|
      run_job(fault, code: 1)
      check_summary("-", "Failed")
      refute_match(/^git (init|push) /, @calls)
      assert_equal 1, @calls.scan(/^git ls-remote .* refs\/heads\/master$/).length
      assert_equal 1, @calls.scan(/^git ls-remote .*pot\/master/).length
      assert_equal 3, @calls.scan(/^curl /).length if %w[timeout 429 503].include?(fault)
      assert_equal 1, @calls.scan(/^curl /).length if fault == "403"
      assert_equal 0, @calls.scan(/^curl /).length if %w[short wrong].include?(fault)
      assert_equal 3, @calls.scan(/^git clone .* git$/).length if fault == "source-clone"
      assert_equal (%w[timeout 429 503 source-clone].include?(fault) ? 2 : 0), @calls.scan(/^sleep /).length
      assert_equal before, head
      assert_equal old_report, report
    end
    git("source", "update-ref", "-d", "refs/heads/master")
    run_job(code: 1)
    assert_equal 1, @calls.scan(/^git ls-remote /).length
    refute_match(/^git (init|clone|push) /, @calls)
    assert_equal before, head
    git("source", "update-ref", "refs/tags/master", @a)
    git("source", "update-ref", "refs/heads/master", @a)
    run_job("tag", code: 1)
    assert_equal 1, @calls.scan(/^git clone .* git$/).length
    refute_match(/^(sleep |git (init|push) )/, @calls)
    assert_equal before, head
  end

  def test_git_retry_budget
    run_job(source: @a)
    assert_equal 1, @calls.scan(/^git ls-remote .*owner\/test #{REF}$/).length
    refute_match(/^sleep /, @calls)
    assert_equal 1, @calls.scan(/^git init /).length
    git("source", "update-ref", "refs/heads/master", @b)
    run_job
    assert_equal 1, @calls.scan(/^git ls-remote .*pot\/master/).length
    assert_equal 1, @calls.scan(/^git clone .*pot-changes$/).length
    before = head
    old_report = report
    git("source", "update-ref", "refs/heads/master", @a)
    {"network" => /^git ls-remote .*owner\/test #{REF}$/,
     "clone" => /^git clone .*pot\/master https:\/\/github.com\/owner\/test pot-changes$/}.each do |fault, operation|
      failures = ["", "连接失败", "connection failed", "HTTP 403", "404"].map { |message| ["128", message] }
      failures << ["2", "missing"] if fault == "clone"
      failures.each do |rc, message|
        @env.update("GIT_ERROR" => message, "GIT_RC" => rc)
        run_job(fault, code: 1)
        attempts = rc == "2" ? 1 : 3
        assert_equal attempts, @calls.scan(operation).length
        assert_equal attempts - 1, @calls.scan(/^sleep /).length
        assert_equal 1, @calls.scan(/^git ls-remote .* refs\/heads\/master$/).length
        refute_match(/^git (init|push|clone .* git$)/, @calls)
        assert_equal before, head
        assert_equal old_report, report
      end
      @env.update("RECOVER" => "yes", "GIT_RC" => "128")
      run_job(fault)
      assert_equal 3, @calls.scan(operation).length
      assert_equal 2, @calls.scan(/^sleep /).length
      check_tree(@a, "A")
      git("target", "update-ref", REF, before)
      @env.delete("RECOVER")
    end
  end

  {"interrupt" => 97, "reject" => 1, "lost" => 128}.each do |fault, code|
    define_method("test_retry_after_#{fault}") do
      run_job
      before = head
      git("source", "update-ref", "refs/heads/master", @a)
      run_job(fault, code: code)
      check_summary(@a, "Failed", "Passed")
      assert_equal fault == "interrupt" ? 0 : 1, @calls.scan(/^git push /).length
      assert_equal before, head unless fault == "lost"
      run_job(skip: fault == "lost")
      assert_equal before, git("target", "rev-parse", "#{REF}^")
      assert_equal 1, report.scan(/^#################### /).length
      check_tree(@a, "A")
    end
  end
end
