require "fileutils"
require "json"
require "nokogiri"
require "tmpdir"

def check(condition, message)
  abort message unless condition
end

def build(source, destination, baseurl: "")
  built = system(
    {"JEKYLL_ENV" => "production"},
    "bundle", "exec", "jekyll", "build", "--source", source,
    "--destination", destination, "--baseurl", baseurl
  )
  check(built, "Jekyll build failed")
  html = File.read(File.join(destination, "snapping", "index.html"))
  check(!html.match?(/juicer/i), "Juicer still appears in the rendered page")
  check(html.include?("Pixel 10 Pro") && html.include?("flickr.com"), "Snapping intro changed")
  Nokogiri::HTML(html)
end

fixtures = File.expand_path("fixtures", __dir__)
sample = JSON.parse(File.read(File.join(fixtures, "graph.json"))).fetch("data")
Dir.mktmpdir("photos-render-") do |dir|
  source = File.join(dir, "docs")
  destination = File.join(dir, "_site")
  FileUtils.mkdir_p(source)
  Dir.children(Dir.pwd).each do |name|
    next if name.start_with?(".") || %w[_site vendor].include?(name)
    FileUtils.cp_r(name, source)
  end

  data = File.join(source, "_data", "photos.json")
  FileUtils.rm_f(data)
  fallback = build(source, destination)
  check(fallback.at_css('a[href="https://www.instagram.com/davorg/"]'), "Missing profile fallback")
  check(!fallback.at_css(".instagram-gallery"), "An empty gallery was rendered")

  images = File.join(source, "images", "instagram")
  FileUtils.mkdir_p(images)
  photos = sample.map do |post|
    name = "#{post.fetch("id")}.jpg"
    FileUtils.cp(File.join(fixtures, "still.jpg"), File.join(images, name))
    {
      id: post.fetch("id"), caption: post.fetch("caption", ""), timestamp: post.fetch("timestamp"),
      type: post.fetch("media_type"), permalink: post.fetch("permalink"), image: "/images/instagram/#{name}"
    }
  end
  remote_image = "https://images.dave.org.uk/instagram/#{photos.last.fetch(:id)}.jpg"
  photos.last[:image] = remote_image
  photos[1][:caption] = "First line\r\nSecond line\r\n \t\r\nCafé <strong>in town</strong>\r\n\r\n\r\n#photos"
  photos[2][:caption] = " \n\t "
  photos.last.delete(:timestamp)

  File.write(data, JSON.generate(photos))
  baseurl = "/preview"
  page = build(source, destination, baseurl: baseurl)
  tiles = page.css(".instagram-gallery figure")
  check(tiles.size == 10, "Expected one tile per fixture")
  check(page.at_css(%(link[href="#{baseurl}/assets/css/photos.css"])), "Missing local gallery CSS")
  date = tiles[8].at_css("a + time")
  check(date && date["datetime"] == "2026-12-07" && date.text == "07, Dec, 2026",
        "Expected the formatted post date immediately after the image link")
  check(tiles[3].at_css("time"), "Dates should render on photos without captions")
  check(!tiles.last.at_css("time"), "A missing timestamp should omit the date")
  check(tiles[0].at_css("figcaption > p").text == photos[0][:caption], "Caption did not round-trip")
  check(!tiles[0].at_css("details"), "A single paragraph with a line break should stay visible")
  check(!tiles[0].at_css("script"), "Caption HTML was rendered")
  check(!tiles[2].at_css("figcaption"), "Blank captions should omit figcaption")
  check(!tiles[3].at_css("figcaption"), "Missing captions should omit figcaption")

  caption = tiles[1].at_css("figcaption")
  check(tiles[1].at_css("figcaption > p")&.text == "First line\nSecond line", "First paragraph should stay visible")
  disclosure = caption.at_css("details")
  check(disclosure && !disclosure.key?("open") && disclosure.at_css("summary"), "Extra paragraphs should start collapsed")
  check(disclosure.at_css("summary").text == "More...", "Expected a short disclosure label")
  check(disclosure.css("p").map(&:text) == ["Café <strong>in town</strong>", "#photos"],
        "Extra paragraphs should preserve text and escape HTML")
  check(!disclosure.at_css("strong"), "Extra caption HTML was rendered")
  check(tiles[1].at_css("a")["aria-label"] == "First line Second line — View on Instagram",
        "Image link should use the visible paragraph")
  check(tiles[1].at_css(".instagram-gallery__type").text == "Video", "Video marker missing")
  check(tiles[4].at_css(".instagram-gallery__type").text == "Carousel", "Carousel marker missing")
  tiles.zip(photos).each do |tile, photo|
    link = tile.at_css("a")
    image = link.at_css("img")
    check(link["href"] == photo[:permalink] && link["aria-label"].end_with?("View on Instagram"),
          "Missing permalink or accessible name")
    check(image["loading"] == "lazy", "Expected a lazy-loaded still")
    if photo[:image] == remote_image
      check(image["src"] == remote_image, "The HTTPS image URL changed during rendering")
    else
      check(image["src"] == baseurl + photo[:image], "The local image URL is missing the base path")
      check(File.file?(File.join(destination, photo[:image])), "A gallery image is missing from the site")
    end
  end
  check(!page.at_css(".instagram-gallery script"), "Gallery depends on JavaScript")
end

puts "Gallery rendering passed with and without generated data."
