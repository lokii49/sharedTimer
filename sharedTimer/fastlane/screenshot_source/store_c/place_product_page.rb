# Uploads each language's product page header and Search Results image to the app's
# asset library and places them on the editable version (1.0.18, 2026-12-30), replacing
# any placement of the same type (a new version carries the last one's header over).
# The asset library API isn't in Apple's published reference yet: reserve
# (POST appAssetLibraryImages, category CREATIVE_ASSETS, no specId, no checksum), PUT the
# bytes to the upload operations (their own headers only), PATCH uploaded: true, wait
# past UPLOAD_COMPLETE, then DELETE old placements and POST appAssetLibraryPlacements.
#
#   cd sharedTimer/fastlane
#   PATH=/opt/homebrew/opt/ruby/bin:$PATH GEM_HOME=~/.local/share/fastlane/4.0.0 \
#     GEM_PATH=~/.local/share/fastlane/4.0.0:/opt/homebrew/Cellar/fastlane/<ver>/libexec \
#     ruby screenshot_source/store_c/place_product_page.rb api_key.json product_page [en-GB,fr-FR,…]
#
# English's files are product_page/header.png and search_results.png; the others' are in
# product_page/<locale>/. ASC_VERSION names the version (default 1.0.18); ASC_ONLY=search or
# ASC_ONLY=header places just that one.
require "spaceship"; require "json"; require "net/http"; require "uri"
key, root, only = ARGV[0], ARGV[1], ARGV[2]
k = JSON.parse(File.read(key))
Spaceship::ConnectAPI.token = Spaceship::ConnectAPI::Token.create(key_id: k["key_id"], issuer_id: k["issuer_id"], key: k["key"])
c = Spaceship::ConnectAPI.tunes_request_client
app = Spaceship::ConnectAPI::App.find("com.lokesh.sharedTimer")
v = app.get_edit_app_store_version(platform: Spaceship::ConnectAPI::Platform::IOS)
abort "wrong version" unless v && v.version_string == (ENV["ASC_VERSION"] || "1.0.18") && v.app_store_state == "PREPARE_FOR_SUBMISSION"
lib = c.get("v1/apps/#{app.id}/assetLibrary").body["data"]["id"]
puts "library #{lib}"

def upload(c, lib, path, name)
  bytes = File.binread(path)
  r = c.post("v1/appAssetLibraryImages", {data: {type: "appAssetLibraryImages",
        attributes: {fileName: name, fileSize: bytes.bytesize, category: "CREATIVE_ASSETS", referenceName: name},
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

locs = v.get_app_store_version_localizations.sort_by(&:locale)
locs.select! { |l| only.split(",").include?(l.locale) } if only
locs.each do |l|
  dir = l.locale == "en-GB" ? root : File.join(root, l.locale)
  plan = {"PRODUCT_PAGE_HEADER_ASSET" => "header.png", "APP_STORE_SEARCH_RESULTS_ASSET" => "search_results.png"}
  plan.select! { |type, _| type.start_with?(ENV["ASC_ONLY"] == "search" ? "APP_STORE_SEARCH" : "PRODUCT_PAGE") } if ENV["ASC_ONLY"]
  existing = c.get("v1/appStoreVersionLocalizations/#{l.id}/placements", {include: "image"}).body["data"] rescue (puts "no placements route: #{$!.message[0,200]}"; [])
  plan.each do |type, file|
    path = File.join(dir, file)
    # Reference names must be unique in the library, so each upload carries its time.
    img, state = upload(c, lib, path, "#{l.locale}-#{File.basename(file, '.png')}-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}.png")
    existing.select { |p| p["attributes"]["placementType"] == type }.each do |p|
      old = p.dig("relationships", "image", "data", "id")
      c.delete("v1/appAssetLibraryPlacements/#{p['id']}")
      # The replaced image goes too, unless another version still places it (refused).
      (c.delete("v1/appAssetLibraryImages/#{old}") rescue puts("  kept #{old}: #{$!.message[0, 80]}")) if old
    end
    pl = c.post("v1/appAssetLibraryPlacements", {data: {type: "appAssetLibraryPlacements", attributes: {placementType: type},
          relationships: {image: {data: {type: "appAssetLibraryImages", id: img}},
                          appStoreVersionLocalization: {data: {type: "appStoreVersionLocalizations", id: l.id}}}}}).body["data"]
    puts "#{l.locale} #{type.sub('_ASSET','')} image #{state} placement #{pl['attributes']['state']}"
  end
end
