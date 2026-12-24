class AddIndexToHeatsNumber < ActiveRecord::Migration[8.1]
  def change
    # Heats are looked up by number on every judge's heat change and every counter refresh.
    add_index :heats, :number
  end
end
