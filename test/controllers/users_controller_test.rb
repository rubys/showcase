require "test_helper"

class UsersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
  end

  test "should get index" do
    get users_url
    assert_response :success
  end

  test "should get new" do
    get new_user_url
    assert_response :success
  end

  test "should create user" do
    assert_difference("User.count") do
      sites =  @user.sites.split(',').map {|name| [name, 1]}.to_h
      post users_url, params: { user: { email: @user.email + '2', link: @user.link, name1: @user.name1, name2: @user.name2, password: @user.password, sites: sites, token: @user.token, userid: @user.userid + '2'} }
    end

    assert_redirected_to users_url
  end

  test "should show user" do
    get user_url(@user)
    assert_response :success
  end

  test "should get edit" do
    get edit_user_url(@user)
    assert_response :success
  end

  test "should update user" do
    sites =  @user.sites.split(',').map {|name| [name, 1]}.to_h
    patch user_url(@user), params: { user: { email: @user.email + '2', link: @user.link, name1: @user.name1, name2: @user.name2, password: @user.password, password_confirmation: @user.password, sites: sites, token: @user.token, userid: @user.userid + '2' } }
    assert_redirected_to users_url
  end

  def details(**changes)
    { email: 'x@example.com', name1: 'X', name2: '', userid: 'x', password: 'sesame99', password_confirmation: 'sesame99', **changes }
  end

  def assert_hashed(user, password = 'sesame99')
    assert user.password.start_with?("#{user.userid}:"), 'not a name and a hashed password'
    assert_not_includes user.password, password
    Tempfile.create('htpasswd') do |file|
      file.puts user.password
      file.flush
      _, status = Open3.capture2e('htpasswd', '-vi', file.path, user.userid, stdin_data: password)
      assert status.success?, 'the password is not accepted'
    end
  end

  test "should hash the password of a user with spaces in the name" do
    post users_url, params: { user: details(userid: 'Three Word Name') }
    assert_redirected_to users_url
    assert_hashed User.find_by!(userid: 'Three Word Name')

    patch user_url(@user), params: { user: details(userid: 'Joe At Home') }
    assert_redirected_to users_url
    assert_hashed @user.reload
  end

  test "should not give a userid to a shell" do
    trace = Rails.root.join('tmp', "shell-#{Process.pid}")
    ["x; touch #{trace}", "$(touch #{trace})", "x | touch #{trace}"].each do |userid|
      post users_url, params: { user: details(userid: userid) }
      assert_not File.exist?(trace), userid
      assert_hashed User.find_by!(userid: userid)
    end
  ensure
    File.delete(trace) if File.exist?(trace)
  end

  test "should not save a password that can't be hashed" do
    ['a:b', '-D', "a\nb", 'x' * 300].each do |userid|
      assert_no_difference("User.count") do
        post users_url, params: { user: details(userid: userid) }
      end
      assert_response :unprocessable_content
      assert_not_includes response.body, 'sesame99'

      before = @user.reload.attributes
      patch user_url(@user), params: { user: details(userid: userid) }
      assert_response :unprocessable_content
      assert_equal before, @user.reload.attributes
    end
  end

  test "should hash a password that comes without a confirmation or a userid" do
    post users_url, params: { user: details.except(:password_confirmation) }
    assert_hashed User.find_by!(userid: 'x')

    user = users(:two)
    patch password_verify_url(token: user.token), params: { user: { password: 'sesame99', password_confirmation: 'sesame99' } }
    assert_response :ok
    assert_hashed user.reload
    assert_equal '', user.token
  end

  test "should keep the password if none is given, or if they don't match" do
    patch user_url(@user), params: { user: details(userid: 'joe', password: '', password_confirmation: '') }
    assert_redirected_to users_url
    assert_equal 'MyString', @user.reload.password

    patch user_url(@user), params: { user: details(userid: 'joe', password_confirmation: 'other') }
    assert_response :unprocessable_content
    assert_equal 'MyString', @user.reload.password
  end

  test "should only reset a password with a token" do
    [nil, ''].each do |none|
      @user.update_columns(token: none)
      before = @user.reload.attributes

      ['', '?token=', '?token=%20', '?token[]=', '?token[a]=', '?token=wrong'].each do |query|
        get "/password/verify#{query}"
        assert_response :gone, query
        assert_not_includes response.body, @user.email, query

        patch "/password/verify#{query}", params: { user: { password: 'sesame99', password_confirmation: 'sesame99' } }
        assert_response :gone, query
        assert_equal before, @user.reload.attributes, query
      end
    end
  end

  test "should not change what a user has access to when resetting a password" do
    user = users(:two)
    sites = user.sites
    patch password_verify_url(token: user.token), params: { user: { password: 'sesame99', password_confirmation: 'sesame99', sites: { index: 1 } } }
    assert_response :ok
    assert_hashed user.reload
    assert_equal sites, user.sites
  end

  test "should destroy user" do
    assert_difference("User.count", -1) do
      delete user_url(@user)
    end

    assert_response 303
    assert_redirected_to users_url
    assert_equal flash[:notice], 'joe was successfully removed.'
  end
end
