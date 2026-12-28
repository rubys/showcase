require "test_helper"

class CertificatesTest < ActionDispatch::IntegrationTest
  # certificate.pdf is letter, landscape, and has a front and a back.
  def template(name = 'certificate.pdf', type = 'application/pdf')
    fixture_file_upload(name, type)
  end

  def data_for(**fields)
    post "#{people_certificates_path}.typst", params: { template: template, **fields }
    assert_response :success
    files = JSON.parse(response.body)
    assert_equal file_fixture('certificate.pdf').binread, Base64.strict_decode64(files['template']) unless fields[:template]
    JSON.parse(Base64.strict_decode64(files['data.json']))
  end

  # What's on each page.
  def printed(**fields)
    skip "Typst isn't installed" unless system('typst', '--version')
    post people_certificates_url, params: { template: template, **fields }
    assert_response :success
    assert_equal 'application/pdf', response.media_type
    file = Tempfile.new('certificates', binmode: true)
    file.write(response.body)
    file.close
    text, status = Open3.capture2('pdftotext', file.path, '-')
    assert status.success?
    text.split("\f").map { |page| page.split("\n").reject(&:empty?) }
  end

  test "the form" do
    get people_certificates_url
    assert_response :success
    assert_select 'input[type=file][name=template]'
    assert_select 'input[type=hidden][name=pages][value="1"]'
  end

  test "for all students, a studio's, or one" do
    students = Person.where(type: 'Student').where.not(studio_id: nil)
    assert_equal students.map(&:display_name).sort, data_for['names'].sort

    studio = students.first.studio
    assert_equal studio.people.where(type: 'Student').map(&:display_name).sort, data_for(studio_id: studio.id)['names'].sort
    assert_equal [students.first.display_name], data_for(studio_id: studio.id, person_id: students.first.id)['names']
  end

  test "where names go, how large, and which color" do
    data = data_for(x: 10, y: 20, width: 300, height: 40, 'font-size' => 24, 'font-color' => '255 255 255', pages: 2)
    assert_equal({ 'x' => 10, 'y' => 20, 'width' => 300, 'height' => 40, 'size' => 24, 'color' => [255, 255, 255], 'pages' => 2, 'picture' => false },
      data.slice('x', 'y', 'width', 'height', 'size', 'color', 'pages', 'picture'))
    assert_equal [0, 0, 0], data_for('font-color' => 'red')['color']
    assert_equal true, data_for(template: template('certificate.png', 'image/png'))['picture']
  end

  test "names are spelled as they are, and only on the front" do
    student = people(:Kathryn)
    student.update! name: 'Wałęsa, José'
    assert_equal [['Front', 'José Wałęsa'], ['Back']], printed(person_id: student.id, pages: 2)
  end

  test "an image can be the template" do
    assert_equal [[people(:Kathryn).display_name]], printed(person_id: people(:Kathryn).id, template: template('certificate.png', 'image/png'))
  end

  test "without Typst, a PDF still can be" do
    ENV['TYPST'] = 'no-such-program'
    student = people(:Kathryn)
    post people_certificates_url, params: { template: template, person_id: student.id }
    assert_response :success
    assert_equal 'application/pdf', response.media_type
    assert_equal 2, CombinePDF.parse(response.body).pages.length

    post people_certificates_url, params: { template: template('certificate.png', 'image/png') }
    assert_response :unprocessable_content
    assert_select '#alert', /images can't be used/
  ensure
    ENV.delete 'TYPST'
  end

  test "templates that can't be used" do
    post people_certificates_url
    assert_response :unprocessable_content
    assert_select '#alert', /required/

    post people_certificates_url, params: { template: template('deployed.json', 'application/json') }
    assert_response :unprocessable_content
    assert_select '#alert', /must be a PDF or image/

    skip "Typst isn't installed" unless system('typst', '--version')
    post people_certificates_url, params: { template: template('deployed.json', 'application/pdf') }
    assert_response :unprocessable_content
    assert_select '#alert', /can't be read/
  end
end
