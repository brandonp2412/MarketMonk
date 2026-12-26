require "json"

platform :android do
  desc "Add release-notes/<version>.txt to the release history shown in the app"
  lane :history do |options|
    version = options[:version]
    notes = release_notes(version).strip
    path = File.join(APP_ROOT, "assets", "release_history.json")
    entries = JSON.parse(File.read(path, encoding: "UTF-8")).reject { |entry| entry["version"] == version }
    repository = "https://github.com/brandonp2412/MarketMonk"
    entries.unshift(
      "version" => version,
      "date" => Time.now.utc.strftime("%Y-%m-%d"),
      "sourceUrl" => "#{repository}/compare/v#{entries.first["version"]}...v#{version}",
      "changes" => [notes]
    )
    File.write(path, "#{JSON.pretty_generate(entries)}\n")
  end
end
