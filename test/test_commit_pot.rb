require_relative "pot_pipeline"

class CommitPotTest < PotPipelineTest
  def seed_reports(*names)
    names.each do |name|
      path = File.join(@tmp, "seed", name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "original #{name}\n")
    end
    File.write("#{@tmp}/seed/README.md", "Daily reports\n")
    FileUtils.mkdir_p("#{@tmp}/seed/po")
    File.write("#{@tmp}/seed/po/git.pot", "header\n\nB\n")
    git("seed", "add", ".")
    git("seed", "commit", "-m", "Seed daily reports")
    git("seed", "push", "../target", "master:#{REF}")
  end

  def test_archive_batches_reports_with_a_pot_update
    old = %w[2018-12-31.diff 2019-10-01.diff 2019-11-01.diff]
    kept = %w[2019-11-02.diff 2019/2019-01-01.diff nested/2017-01-01.diff 2018-02-29.diff notes.diff]
    seed_reports(*old, *kept)
    before = head
    run_job(source: @a)
    check_summary(@a, "Published (POT updated), archived 3", "Passed", "2020-01-01.diff")
    assert_equal before, git("target", "rev-parse", "#{REF}^")
    files = git("target", "ls-tree", "-r", "--name-only", REF).lines.map(&:chomp)
    old.each do |name|
      refute_includes files, name
      assert_equal "original #{name}", git("target", "show", "#{REF}:#{name[0, 4]}/#{name}")
    end
    kept.each { |name| assert_includes files, name }
    assert_includes report, "+A"
    run_job(skip: true)
    refute_match(/^git mv /, @calls)
  end

  def test_three_month_boundary_and_leap_day_on_footprint_update
    stub_command("date", "echo 2020-05-31")
    seed_reports("2020-02-29.diff", "2020-03-31.diff", "2020-04-01.diff")
    baseline = head
    run_job
    assert_equal ".latest-footprint", git("target", "diff", "--name-only", baseline, REF)
    stub_command("date", "echo 2020-06-01")
    run_job(skip: true)
    refute_match(/^git mv /, @calls)
  end

  def test_archive_on_footprint_update_clamps_the_cutoff_to_month_end
    stub_command("date", "echo 2020-04-30")
    seed_reports("2019-12-31.diff", "2020-02-29.diff", "2020-03-01.diff")
    run_job
    check_summary(@b, "Published (footprint updated), archived 2")
    assert_equal "original 2020-02-29.diff", git("target", "show", "#{REF}:2020/2020-02-29.diff")
    assert_equal "original 2020-03-01.diff", git("target", "show", "#{REF}:2020-03-01.diff")
    refute_includes @calls, "check-po"
  end

  def test_archive_conflict_blocks_publication
    seed_reports("2019-01-01.diff", "2019/2019-01-01.diff")
    before = head
    run_job(code: 1)
    assert_includes @log, "Refusing to overwrite"
    refute_match(/^git (mv|push) /, @calls)
    assert_equal before, head
  end

  def test_archive_checks_all_year_directories_before_moving_reports
    seed_reports("2018-01-01.diff", "2019-01-01.diff", "2019")
    before = head
    run_job(code: 1)
    refute_match(/^git (mv|push) /, @calls)
    assert_includes @log, "Invalid archive directory: 2019"
    assert_equal before, head
  end

  def test_archive_rejects_a_symlinked_year_directory
    File.symlink("po", "#{@tmp}/seed/2019")
    seed_reports("2019-01-01.diff")
    before = head
    run_job(code: 1)
    assert_includes @log, "Invalid archive directory: 2019"
    refute_match(/^git (mv|push) /, @calls)
    assert_equal before, head
  end

  def test_unchanged_footprint_and_pot_do_not_request_publication
    dir = new_workspace
    repo = init_target(dir)
    %w[git pot-changes].each do |name|
      FileUtils.mkdir_p("#{dir}/#{name}/po")
      File.write("#{dir}/#{name}/po/git.pot", "header\n\nA\n")
    end
    record = "#{@a}\trefs/heads/master\n"
    File.write("#{dir}/footprint.remote", record)
    File.write("#{dir}/pot-changes/.latest-footprint", record)
    File.write("#{repo}/2018-01-01.diff", "keep")
    git(repo, "add", ".latest-footprint", "po/git.pot", "2018-01-01.diff")
    git(repo, "-c", "user.name=Tester", "-c", "user.email=test@example.org", "commit", "-m", "Baseline")
    before = git(repo, "rev-parse", "HEAD")
    assert_empty run_script("commit", dir)
    assert_equal before, git(repo, "rev-parse", "HEAD")
    assert_equal "keep", File.read("#{repo}/2018-01-01.diff")
    refute_includes File.read(@env["LOG"]), "check-po"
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
end
