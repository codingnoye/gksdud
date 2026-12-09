require 'json'
require 'open3'
require 'tempfile'

repo, tag = ARGV
abort 'Usage: publish-release.rb OWNER/REPO vVERSION' unless ARGV.length == 2 &&
  repo.match?(/\A[A-Za-z0-9][A-Za-z0-9-]*\/[A-Za-z0-9][A-Za-z0-9_.-]*\z/) &&
  tag.match?(/\Av\d+\.\d+\.\d+\z/)
summary = ENV.fetch('RELEASE_SUMMARY', '').strip
abort 'Release summary is required' if summary.empty?
# The app asks users to confirm a warning before an update installs its version.
warning = ENV.fetch('RELEASE_WARNING', '').strip
summary += "\n\n### 경고\n\n#{warning}" unless warning.empty?
# Thanks to contributors and other notes, shown on GitHub but not in the app; the section goes when there is none.
misc = ENV.fetch('RELEASE_MISC', '').strip
# Apps up to 1.7.1 only take the latest release, which stays on the bridge release while a newer one is not marked.
latest = ENV.fetch('MAKE_LATEST', 'true') == 'false' ? '--latest=false' : '--latest'

output, status = Open3.capture2e('gh', 'release', 'view', tag, '--repo', repo,
                              '--json', 'tagName,isDraft,isPrerelease')
abort output unless status.success?
release = JSON.parse(output)
abort 'Expected the requested stable release' unless release.fetch('tagName') == tag &&
  release.fetch('isPrerelease') == false
# The download page follows the highest stable release: this one, published now or run again, unless a higher one is out.
def newest?(repo, tag)
  output, status = Open3.capture2e('gh', 'release', 'list', '--repo', repo, '--exclude-drafts', '--exclude-pre-releases',
                                   '--limit', '100', '--json', 'tagName')
  return warn("Could not list releases; the download page stays: #{output}") unless status.success?
  stable = JSON.parse(output).map { |item| item.fetch('tagName') }.grep(/\Av\d+\.\d+\.\d+\z/)
  stable.max_by { |name| Gem::Version.new(name.delete_prefix('v')) } == tag
end

if release.fetch('isDraft')
  notes = File.read(File.expand_path('../.github/RELEASE_NOTES.md', __dir__))
  marker = '<!-- 게시 전 이 버전의 사용자용 변경 요약을 짧게 작성하세요. 앱이 이 구역을 표시합니다. -->'
  abort 'Expected one release summary placeholder' unless notes.scan(marker).length == 1
  misc_marker = '<!-- 기여해 주신 분들(병합한 PR, 관련 이슈와 참고한 PR의 작성자) 등 그 밖의 내용. 비우면 이 구역을 지웁니다. -->'
  misc_section = "### 기타\n\n#{misc_marker}\n\n"
  abort 'Expected one other notes placeholder' unless notes.scan(misc_section).length == 1
  notes = notes.sub(misc_section) { misc.empty? ? '' : "### 기타\n\n#{misc}\n\n" }
  Tempfile.create(['gksdud-release-notes-', '.md']) do |file|
    file.write(notes.sub(marker) { summary })
    file.flush
    success = system('gh', 'release', 'edit', tag, '--repo', repo,
                     '--notes-file', file.path, '--draft=false', latest)
    abort 'Could not publish the verified draft' unless success
  end
else
  puts 'Stable release is already published. No release metadata or assets changed.'
end
File.write(ENV['GITHUB_OUTPUT'], "newest=true\n", mode: 'a') if ENV['GITHUB_OUTPUT'] && newest?(repo, tag)
