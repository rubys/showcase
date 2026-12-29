# Somewhere that events run: a region of Fly.io, a server, or Cloudflare.
class Host < ApplicationRecord
  KINDS = %w[fly server cloudflare]
  APPS = %w[showcase moon-river]

  normalizes :key, with: -> key { key.strip }

  validates :key, presence: true, uniqueness: true
  validates :kind, inclusion: { in: KINDS }
  validates :app, inclusion: { in: APPS }
  # Rails doesn't run there
  validates :app, exclusion: { in: %w[showcase], message: "can't run on Cloudflare" }, if: -> { kind == 'cloudflare' }

  has_many :showcases, dependent: :restrict_with_error

  # Where a new event goes: with the studio's others of that year, or else to where the studio is
  # set to go, or else to the nearest of those that take new events.
  def self.for(location, year)
    location.showcases.where(year: year).where.not(host_id: nil).order(:id).first&.host || for_studio(location)
  end

  def self.for_studio(location)
    hosts = where(accepts_new: true).order(:key).to_a
    key = RegionConfiguration.select_region_for_location(location,
      hosts.select { |host| host.latitude && host.longitude }.to_h { |host| [host.key, [host.latitude, host.longitude]] })
    hosts.find { |host| host.key == key } || (hosts.first if hosts.one?)
  end

  # Makes hosts of the regions, and gives every event that has none the host that it's on now.
  def self.fill
    transaction do
      RegionConfiguration.load_available_regions.each do |code, (latitude, longitude)|
        find_or_create_by!(key: code) do |host|
          host.name = Region.find_by(code: code)&.location
          host.latitude, host.longitude = latitude, longitude
        end
      end

      Location.includes(:showcases).find_each do |location|
        events = location.showcases.select { |showcase| showcase.host_id.nil? }
        next if events.empty? || !(host = for_studio(location))
        Showcase.where(id: events.map(&:id)).update_all(host_id: host.id)
      end
    end
  end
end
