# 校验 root 口令是否等于指定口令文件内容（只读，不修改任何东西）。
# 用法: ROOT_PW_FILE=<path> RAILS_ENV=production bundle exec rails runner tmp/check-root-pw.rb
u = User.find_by_username('root')
abort('ERR: root user not found') unless u

pw_file = ENV['ROOT_PW_FILE'] || '/root/.gitlab-rootpass'
abort("ERR: not readable: #{pw_file}") unless File.readable?(pw_file)

pw = File.read(pw_file).strip
abort('ERR: empty pw') if pw.empty?

puts "valid=#{u.valid_password?(pw)} active=#{u.active?} admin=#{u.admin?} created_at=#{u.created_at}"
