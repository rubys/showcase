require "test_helper"

# What's exported from the Publish page.
class ExportsTest < ActionDispatch::IntegrationTest
  setup do
    Score.destroy_all
    @judge = people(:Kathryn).dup.tap { |judge| judge.update!(name: 'Marks, Jo', type: 'Judge', level: nil, age: nil, back: nil, role: nil, studio: studios(:zero)) }
    @heat = Heat.where(number: 1..).order(:id).first
  end

  def comments
    get comments_scores_url(format: :csv)
    assert_response :success
    CSV.parse(response.body, headers: true).map(&:to_h)
  end

  def sheets(url)
    get url
    assert_response :success
    JSON.parse(response.body)
  end

  test "comments have the student's own studio" do
    lead, follow = people(:Arthur).dup, people(:Kathryn).dup
    lead.update! name: 'Lead, Lee', type: 'Professional', studio: studios(:one), back: nil
    follow.update! name: 'Follow, Fay', type: 'Student', studio: studios(:two)
    @heat.entry.update_columns lead_id: lead.id, follow_id: follow.id
    Score.create! judge: @judge, heat: @heat, comments: 'Nice'
    assert_equal [['Follow, Fay', studios(:two).name]], comments.map { |row| row.values_at('Student', 'Studio') }
  end

  test "comments on all that a student danced in a category" do
    category = Category.first
    Score.create! judge: @judge, heat_id: -category.id, person: people(:Kathryn), comments: 'All good'
    Score.create! judge: @judge, heat: @heat, comments: 'Nice'
    row = comments.first
    assert_equal [nil, category.name, people(:Kathryn).name, nil, people(:Kathryn).studio.name, 'Marks, Jo', 'All good'], row.values
    assert_operator comments.length, :>, 1
  end
end
