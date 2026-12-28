# PDFs made by Typst (https://typst.app) rather than by printing a web page.
#
# A view such as studios/invoice.typst.ruby answers with everything needed to
# make the PDF, as JSON: a map of file names to their contents in base 64.
# main.typ is the template, from app/typst, and data.json is what it's to show.
# The print server (fly/applications/printer) and Printable#render_as_pdf write
# these files to an empty directory, and run Typst there.
module TypstHelper
  TYPST = Rails.root.join('app/typst')

  def typst_bundle(template, data)
    data = {
      event: @event.name,
      location: @event.location.to_s.lines.map(&:strip).reject(&:empty?),
      date: localized_date(@event.date, @locale),
      paper: params[:papersize].presence || ENV.fetch('PAPERSIZE', 'letter'),
      scale: @event.font_size.to_s[/\A\s*(\d+(\.\d+)?)%/, 1].then { |size| size ? size.to_f / 100 : 1 },
      **data
    }

    files = {
      'main.typ' => TYPST.join("#{template}.typ").binread,
      'common.typ' => TYPST.join('common.typ').binread
    }

    TYPST.glob('fonts/*.ttf').each { |font| files[font.basename.to_s] = font.binread }

    logo = Rails.public_path.join(EventController.logo)
    if logo.file?
      data[:logo] = "logo#{logo.extname.downcase}"
      files[data[:logo]] = logo.binread
    end

    files['data.json'] = data.to_json
    files.transform_values { |content| Base64.strict_encode64(content) }.to_json
  end
end
