# Where events run. Only the index has any. (regions stays: machines that haven't been deployed to yet read it.)
class CreateHosts < ActiveRecord::Migration[8.0]
  def change
    create_table :hosts do |t|
      t.string :key, null: false, index: { unique: true }
      t.string :name
      t.string :kind, null: false, default: 'fly'
      t.string :app, null: false, default: 'showcase'
      t.string :address
      t.float :latitude
      t.float :longitude
      t.boolean :accepts_new, null: false, default: true

      t.timestamps
    end

    add_reference :showcases, :host, foreign_key: true
  end
end
