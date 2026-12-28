# PDFs made by Typst (https://typst.app) rather than by printing a web page.
#
# A view such as studios/invoice.typst.ruby answers with everything needed to
# make the PDF, as JSON: a map of file names to their contents in base 64.
# main.typ is the template, from app/typst, and data.json is what it's to show.
# The print server (fly/applications/printer) and Printable#render_as_pdf write
# these files to an empty directory, and run Typst there.
module TypstHelper
  TYPST = Rails.root.join('app/typst')

  # images: others that the template uses, from public unless it's a full path. font: what the event chose
  # for its headings, as CSS has it. files: more of them, by name, such as what someone uploaded.
  def typst_bundle(template, data, images: [], font: nil, files: {})
    @event ||= Event.current
    data = {
      event: @event.name,
      location: @event.location.to_s.lines.map(&:strip).reject(&:empty?),
      date: localized_date(@event.date, @locale).presence,
      paper: params[:papersize].presence || ENV.fetch('PAPERSIZE', 'letter'),
      scale: @event.font_size.to_s[/\A\s*(\d+(\.\d+)?)%/, 1].then { |size| size ? size.to_f / 100 : 1 },
      **data
    }

    files = {
      **files,
      'main.typ' => TYPST.join("#{template}.typ").binread,
      'common.typ' => TYPST.join('common.typ').binread
    }

    TYPST.glob('fonts/*.ttf').each { |font| files[font.basename.to_s] = font.binread }

    images.each { |image| files[File.basename(image)] = Rails.public_path.join(image).binread }

    data[:heading_font] = typst_font(font)
    Rails.public_path.glob("fonts/*.ttf").each do |file|
      files[file.basename.to_s] = file.binread if data[:heading_font] && file.basename('.ttf').to_s.start_with?(data[:heading_font])
    end

    logo = Rails.public_path.join(EventController.logo)
    if logo.file?
      data[:logo] = "logo#{logo.extname.downcase}"
      files[data[:logo]] = logo.binread
    end

    files['data.json'] = data.to_json
    files.transform_values { |content| Base64.strict_encode64(content) }.to_json
  end

  private

  # Those in public/fonts, and one of Typst's own that's like Times. Otherwise nil.
  def typst_font(font)
    case font
    when /\ABevan/ then 'Bevan'
    when /\ABerlin Sans/ then 'Berlin Sans FB'
    when /\AAlgerian/ then 'Algerian'
    when /\A(Times|Georgia)/ then 'Libertinus Serif'
    end
  end
end
