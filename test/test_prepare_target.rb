require_relative "pot_repository"

class PrepareTargetTest < PotRepositoryTest
  def test_initializes_target_once_and_preserves_existing_readme
    dir = new_workspace
    repo = init_target(dir)
    assert_empty run_script("prepare-target", dir)
    assert File.directory?("#{dir}/pot-changes/po")
    assert_includes git(repo, "show", "HEAD:README.md"), '# Changes of "po/git.pot" in the master branch'
    assert_equal "GotGit <gotgit@qq.com>", git(repo, "log", "-1", "--format=%an <%ae>")
    first = git(repo, "rev-parse", "HEAD")

    readme = "#{dir}/pot-changes/README.md"
    File.write(readme, "custom README\n")
    assert_empty run_script("prepare-target", dir)
    assert_equal "custom README\n", File.read(readme)
    assert_equal first, git(repo, "rev-parse", "HEAD")
  end
end
