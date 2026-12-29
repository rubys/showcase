namespace :hosts do
  desc 'Make hosts of the regions, and note where each event is'
  task fill: :environment do
    Host.fill
    puts "#{Host.count} hosts; events: #{Showcase.left_joins(:host).group('hosts.key').count}"
  end
end
