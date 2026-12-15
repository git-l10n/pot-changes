require_relative "pot_repository"

class GeneratePotTest < PotRepositoryTest
  def setup
    super
    stub_build
    @dir = new_workspace
    @repo = init_target(@dir)
    git(@repo, "config", "user.name", "Tester")
    git(@repo, "config", "user.email", "test@example.org")
    FileUtils.mkdir_p("#{@dir}/pot-changes/po")
    Dir.mkdir("#{@dir}/git")
    File.write("#{@dir}/git/message", "A\n")
  end

  def test_only_initializes_missing_baseline
    assert_equal({"initialized" => "true"}, run_script("generate", @dir))
    first = git(@repo, "rev-parse", "HEAD")
    assert_equal "header\n\nA", git(@repo, "show", "HEAD:po/git.pot")

    File.write("#{@dir}/git/message", "B\n")
    assert_empty run_script("generate", @dir)
    assert_equal "header\n\nB\n", File.read("#{@dir}/git/po/git.pot")
    assert_equal "header\n\nA\n", File.read("#{@dir}/pot-changes/po/git.pot")
    assert_equal first, git(@repo, "rev-parse", "HEAD")
  end

  def test_parallelism_tracks_available_processors
    stub_command("nproc", "echo 3")
    run_script("generate", @dir)
    assert_equal ["make -C git -j6 pot\n"], File.readlines(@env["LOG"]).grep(/^make /)
  end

  def test_empty_pot_fails_before_initialization
    stub_command("make", "mkdir -p git/po; touch git/po/git.pot")
    assert_empty run_script("generate", @dir, code: 1)
    refute File.exist?("#{@dir}/pot-changes/po/git.pot")
  end
end
