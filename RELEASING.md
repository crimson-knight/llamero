# Releasing llamero

Pull requests and default-branch pushes skip macOS until our own macOS test
VMs take over, so macOS runs on the release commit itself before it is tagged.
Release from a `release/X.Y.Z` branch, so a merge to `main` during the macOS
run cannot start a new commit under it.

1. Commit the version edit on a release branch:

   ```sh
   git switch -c release/X.Y.Z origin/main
   # set `version: X.Y.Z` in shard.yml, then:
   ruby scripts/version_references.rb write
   git commit -am "Release X.Y.Z"
   git push origin release/X.Y.Z
   ```

2. Run the macOS workflows on that exact commit and wait for every macOS job
   to pass before tagging. The push in step 1 starts both; to run them again by
   hand:
   - `gh workflow run specs.yml -R crimson-knight/llamero --ref release/X.Y.Z`
     (or Actions > Specs > Run workflow)
   - `gh workflow run release.yml -R crimson-knight/llamero --ref release/X.Y.Z`
     (or Actions > Release validation > Run workflow): the release chain
     (`mlx-probe.yml`, `fresh-install-ci.yml`, `fresh-install-canary.yml`) as
     a dry run that creates no release.

   Confirm both green runs are on the commit you will tag:

   ```sh
   git rev-parse origin/release/X.Y.Z
   gh run list -R crimson-knight/llamero --branch release/X.Y.Z --json workflowName,headSha,event,conclusion
   ```

   If the branch gets another commit, run both again on the new head.
   The fresh-install canary no longer runs weekly; this run is where it runs.

3. Tag only that commit and push the tag:

   ```sh
   git tag -a vX.Y.Z -m "llamero vX.Y.Z" <the headSha of the green runs>
   git show vX.Y.Z:shard.yml | grep '^version: X.Y.Z$'
   git push origin vX.Y.Z
   ```

   The tag push runs `release.yml`, which checks the tag against `shard.yml`,
   reruns the macOS chain, and creates the GitHub Release when it passes.

4. Merge `release/X.Y.Z` into `main` through a pull request.
