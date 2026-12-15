require_relative "pot_pipeline"

class RetryGitTest < WorkflowTest
  def setup
    super
    @dir = Dir.mktmpdir("workspace", @tmp)
    @script = File.expand_path("../#{SCRIPTS.fetch('skip-if-redundant')}", __dir__)
    # Keep real Git and rm off PATH even if a guard fails.
    @env.update("PATH" => @tmp, "BRANCH" => "master")
    stub_command("git", "exit 128")
    stub_command("rm", "exit 99")
    stub_command("sleep", ":")
  end

  def retry_git(*args, outside: false, code: 1)
    File.write(@env["LOG"], "")
    command = <<~'BASH'
      source "$1"
      work=$PWD
      if [[ $2 == outside ]]; then cd ..; fi
      shift 2
      retry_git "$@"
    BASH
    output, status = Open3.capture2e(@env, "/bin/bash", "-c", command, "test", @script,
                                     outside ? "outside" : "inside", *args, chdir: @dir)
    @calls = File.read(@env["LOG"])
    assert_equal code, status.exitstatus, output + @calls
    output
  end

  def test_rejects_unsafe_destinations_before_git_or_cleanup
    ["/", "/home", "/usr", ".", "..", "../git", "", "other"].each do |path|
      assert_includes retry_git("clone", "remote", path), "Invalid clone destination: #{path}"
      assert_empty @calls
    end
    assert_includes retry_git("clone", "remote", "pot-changes", outside: true),
                    "Refusing clone outside temporary workspace"
    assert_empty @calls
    assert_includes retry_git("fetch", "remote", "git"), "Unsupported Git operation: fetch"
    assert_empty @calls
  end

  def test_preserves_existing_destinations
    Dir.mkdir("#{@dir}/git")
    File.write("#{@dir}/git/marker", "keep")
    File.symlink("missing", "#{@dir}/pot-changes")
    %w[git pot-changes].each do |path|
      assert_includes retry_git("clone", "remote", path), "Clone destination already exists: #{path}"
      assert_empty @calls
    end
    assert_equal "keep", File.read("#{@dir}/git/marker")
    assert_equal "missing", File.readlink("#{@dir}/pot-changes")
  end

  def test_failed_lookup_never_removes_a_directory
    retry_git("ls-remote", "--exit-code", "remote", "refs/heads/master", code: 128)
    assert_equal %w[git sleep git sleep git], @calls.lines.map { |line| line.split.first }
  end
end

class FootprintDecisionTest < WorkflowTest
  def test_missing_file_policy_is_independent_of_path
    script = File.expand_path("../#{SCRIPTS.fetch('skip-if-redundant')}", __dir__)
    command = 'source "$1"; shift; footprint_decision "$@"'
    {"optional" => [0, "generate\n", ""],
     "required" => [1, "", "Missing required footprint: record\n"],
     "unknown" => [1, "", "Invalid footprint policy: unknown\n"]}.each do |policy, expected|
      out, err, status = Open3.capture3(@env, "bash", "-c", command, "test", script,
                                       "record", policy, chdir: @tmp)
      assert_equal expected, [status.exitstatus, out, err], policy
    end
  end
end

class PreparePotTest < PotPipelineTest
  def test_suffix_matches_do_not_shadow_exact_refs
    git("source", "update-ref", "refs/heads/archive/refs/heads/master", @a)
    archive = "refs/heads/archive/#{REF}"
    git("seed", "push", "../target", "master:#{archive}")
    run_job
    check_tree(@b, "B")
    assert_includes @calls, "git init"
    first = head
    run_job(skip: true)
    refute_match(/^git clone /, @calls)
    assert_equal first, head
    assert_equal @b, git("target", "rev-parse", archive)

    git("source", "update-ref", "-d", "refs/heads/master")
    run_job(code: 1)
    assert_includes @prepare_log, "Missing upstream refs/heads/master"
    assert_equal 1, @calls.scan(/^git ls-remote /).length
  end

  def test_first_snapshot_handoff
    dir = new_workspace
    fields = run_script("skip-if-redundant", dir)
    assert_equal({"status" => "no", "oid" => @b}, fields)
    assert_equal "#{@b}\trefs/heads/master\n", File.read("#{dir}/footprint.remote")
    assert_equal @b, git("#{dir}/git", "rev-parse", "HEAD")
    assert_equal REF, git("#{dir}/pot-changes", "symbolic-ref", "HEAD")
    refute File.exist?("#{dir}/pot-changes/README.md")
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
    assert_match(/git init .*pot\/master.*git clone .* git\n.*make -C git -j8 pot.*git push /m, @calls)
    check_tree(@b, "B")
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
    {"missing-body" => "Missing required footprint", "linked-body" => "Refusing symbolic link",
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
    %w[short wrong duplicate malformed timeout 403 429 503 source-clone].each do |fault|
      run_job(fault, code: 1)
      check_summary("-", "Failed")
      refute_match(/^git (init|push) /, @calls)
      assert_equal 1, @calls.scan(/^git ls-remote .* refs\/heads\/master$/).length
      assert_equal 1, @calls.scan(/^git ls-remote .*pot\/master/).length
      assert_equal 3, @calls.scan(/^curl /).length if %w[timeout 429 503].include?(fault)
      assert_equal 1, @calls.scan(/^curl /).length if fault == "403"
      if %w[short wrong duplicate malformed].include?(fault)
        assert_includes @prepare_log, "Invalid ls-remote response for #{REF}"
        refute_match(/^curl /, @calls)
      end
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
end
