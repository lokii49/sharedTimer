# Uploads each language's iPhone Duo screenshots (1.0.18) to the app's asset library and
# places them on the editable version in the Duo group (APP_SCREENSHOT, IPHONE_DUO_PROFILE,
# 2853×2007), in file order, replacing any Duo screenshots already placed. fastlane's
# deliver has no Duo slot. Same asset library steps as place_product_page.rb, with the
# APP_SCREENSHOTS_AND_PREVIEWS category and the placement's placementGroup.
#
#   cd sharedTimer/fastlane
#   PATH=/opt/homebrew/opt/ruby/bin:$PATH GEM_HOME=~/.local/share/fastlane/4.0.0 \
#     GEM_PATH=~/.local/share/fastlane/4.0.0:/opt/homebrew/Cellar/fastlane/<ver>/libexec \
#     ruby screenshot_source/store_c/place_duo.rb api_key.json duo_screenshots [en-GB,fr-FR,…]
#
# ASC_VERSION names the version (default 1.0.18).
require "spaceship"; require "json"; require "net/http"; require "uri"
key, root, only = ARGV[0], ARGV[1], ARGV[2]
k = JSON.parse(File.read(key))
Spaceship::ConnectAPI.token = Spaceship::ConnectAPI::Token.create(key_id: k["key_id"], issuer_id: k["issuer_id"], key: k["key"])
c = Spaceship::ConnectAPI.tunes_request_client
app = Spaceship::ConnectAPI::App.find("com.lokesh.sharedTimer")
v = app.get_edit_app_store_version(platform: Spaceship::ConnectAPI::Platform::IOS)
abort "wrong version" unless v && v.version_string == (ENV["ASC_VERSION"] || "1.0.18") && v.app_store_state == "PREPARE_FOR_SUBMISSION"
lib = c.get("v1/apps/#{app.id}/assetLibrary").body["data"]["id"]
GROUP = "IPHONE_DUO_PROFILE"

def upload(c, lib, path, name, category)
  bytes = File.binread(path)
  r = c.post("v1/appAssetLibraryImages", {data: {type: "appAssetLibraryImages",
        attributes: {fileName: name, fileSize: bytes.bytesize, category: category, referenceName: name},
        relationships: {assetLibrary: {data: {type: "appAssetLibraries", id: lib}}}}}).body["data"]
  id = r["id"]
  r["attributes"]["uploadOperations"].each do |op|
    u = URI(op["url"]); req = Net::HTTPGenericRequest.new(op["method"], true, true, u.request_uri)
    (op["requestHeaders"] || []).each { |h| req[h["name"]] = h["value"] }
    req.body = bytes.byteslice(op["offset"], op["length"])
    res = Net::HTTP.start(u.host, u.port, use_ssl: true) { |h| h.request(req) }
    raise "upload #{res.code}" unless res.code.to_i.between?(200, 299)
  end
  c.patch("v1/appAssetLibraryImages/#{id}", {data: {type: "appAssetLibraryImages", id: id, attributes: {uploaded: true}}})
  60.times do
    a = c.get("v1/appAssetLibraryImages/#{id}").body["data"]["attributes"]
    raise "#{name} FAILED #{a['stateDetails']}" if a["state"] == "FAILED"
    return [id, a["state"]] unless %w[AWAITING_UPLOAD UPLOAD_COMPLETE].include?(a["state"])
    sleep 5
  end
  [id, "still processing"]
end

def duo_placements(c, l)
  c.get("v1/appStoreVersionLocalizations/#{l.id}/placements", {include: "image", limit: 200}).body["data"]
    .select { |p| p["attributes"]["placementType"] == "APP_SCREENSHOT" && p["attributes"]["placementGroup"] == GROUP }
end

locs = v.get_app_store_version_localizations.sort_by(&:locale)
locs.select! { |l| only.split(",").include?(l.locale) } if only
locs.each do |l|
  files = Dir[File.join(root, l.locale, "0[1-9]_Duo_*.png")].sort
  next puts("#{l.locale}: no Duo slides") if files.empty?
  duo_placements(c, l).each do |p|
    old = p.dig("relationships", "image", "data", "id")
    c.delete("v1/appAssetLibraryPlacements/#{p['id']}")
    (c.delete("v1/appAssetLibraryImages/#{old}") rescue puts("  kept #{old}: #{$!.message[0, 80]}")) if old
  end
  files.each do |path|
    stamp = Time.now.utc.strftime("%Y%m%d%H%M%S")
    img, state = upload(c, lib, path, "#{l.locale}-#{File.basename(path, '.png')}-#{stamp}.png", "APP_SCREENSHOTS_AND_PREVIEWS")
    pl = c.post("v1/appAssetLibraryPlacements", {data: {type: "appAssetLibraryPlacements",
          attributes: {placementType: "APP_SCREENSHOT", placementGroup: GROUP},
          relationships: {image: {data: {type: "appAssetLibraryImages", id: img}},
                          appStoreVersionLocalization: {data: {type: "appStoreVersionLocalizations", id: l.id}}}}}).body["data"]
    puts "#{l.locale} #{File.basename(path)} image #{state} placement #{pl['attributes']['state']}"
  end
  placed = duo_placements(c, l)
  puts "#{l.locale}: #{placed.size} Duo screenshots placed"
end
