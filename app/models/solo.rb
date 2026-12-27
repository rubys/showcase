class Solo < ApplicationRecord
  include BlobUploadable

  # Rails 8.0 compatible ordering scope
  scope :ordered, -> { order(arel_table[:order]) }

  belongs_to :heat
  belongs_to :combo_dance, class_name: 'Dance', optional: true
  belongs_to :category_override, class_name: 'Category', optional: true
  has_many :formations, dependent: :destroy
  has_one_attached :song_file, dependent: false

  validates_associated :heat
  validates :order, uniqueness: true

  after_save :upload_blobs, if: -> { song_file.attached? && song_file.blob.created_at > 1.minute.ago }

  # The category that a dance's solos are in, unless they're given another
  def self.usual_category(dance, pro)
    whole = Dance.find_by(name: dance.name, order: 0...) if dance.order.to_i < 0

    kind = dance.heat_length ? 'multi' : 'solo'

    [dance, whole].compact.each do |dance|
      category = (dance["pro_#{kind}_category_id"] if pro) || dance["#{kind}_category_id"]
      category &&= Category.find_by(id: category)
      return category if category
    end

    nil
  end

  # what to show in the 'partners' column.  Special case: show instructors if
  # on the page of the only student in the solo.
  def partners(person = nil)
    students = []
    students << heat.lead if heat.lead.type == "Student"
    students << heat.follow if heat.follow.type == "Student"

    students.delete(person) if person

    if students.empty?
      instructors
    else
      students
    end
  end

  # what to show in the 'instructors' column.  If on the page of an
  # instructor, exclude that instructor.
  def instructors(person = nil)
    if person and person.type == 'Student' and heat.partner(person).type == 'Professional'
      return []
    end

    instructors = formations.map(&:person)
    if heat.entry.instructor_id and not instructors.include? heat.entry.instructor
      instructors.unshift heat.entry.instructor
    end

    instructors.unshift heat.lead if heat.lead.type == "Professional"
    instructors.unshift heat.follow if heat.follow.type == "Professional"

    instructors.delete(person) if person
    instructors
  end

  def download_song_file
    download_blob(song_file.blob)
  end
end
