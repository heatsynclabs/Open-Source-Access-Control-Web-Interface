Dooraccess::Application.routes.draw do
  match 'ipns/import' => 'ipns#import', :as => :import_ipn, via: [:get, :post]
  resources :ipns
  match 'ipns/:id/link' => 'ipns#link', :as => :link_ipn, via: [:get, :post]
  match 'ipns/:id/validate' => 'ipns#validate', :as => :validate_ipn, via: [:get, :post]

  match 'paypal_csvs/assign' => 'paypal_csvs#assign', :as => :assign_paypal_csv, via: [:post]
  resources :paypal_csvs
  match 'paypal_csvs/:id/link' => 'paypal_csvs#link', :as => :link_paypal_csv, via: [:get, :post]

  resources :payments
  resources :resources
  resources :resource_categories, except: :show

  match 'statistics' => 'statistics#index', :as => :statistics, via: [:get, :post]
  match 'statistics/mac_log' => 'statistics#mac_log', :as => :mac_statistics, via: [:get, :post]
  match 'statistics/door_log' => 'statistics#door_log', :as => :door_statistics, via: [:get, :post]
  # The Door stats tab of a member's own profile, loaded into a Turbo Frame.
  get 'statistics/door_stats' => 'statistics#door_stats', :as => :door_stats

  resources :user_certifications
  resources :certifications
  # Stored files go through the app, which checks access (config/initializers/file_storage.rb).
  get 'contracts/:id/document(/:style)' => 'contracts#document', :as => :contract_document, :constraints => { :style => /original|medium|large/ }
  get 'resources/:id/photo/:attachment(/:style)' => 'resources#photo', :as => :resource_photo,
      :constraints => { :attachment => /picture[234]?/, :style => /original|medium|thumb|tiny/ }
  resources :contracts

  match 'contracts/find_for_user/:user_id' => 'contracts#find_for_user', as: 'find_for_user', via: [:get, :post]

  devise_for :users, :skip => :registrations
  devise_scope :user do
    resource :registration,
      :only => [:new, :create, :edit, :update],
      :path => 'users',
      :path_names => { :new => 'sign_up' },
      :controller => 'registrations',
      :as => :user_registration do
        get :cancel
      end
  end

  match 'user_summary/:id' => 'users#user_summary', via: [:get, :post]
  match 'users/activity' => 'users#activity', via: [:get, :post]
  match 'users/new_member_report' => 'users#new_member_report', via: [:get, :post]
  get 'users/merge' => 'users#merge_view'
  post 'users/merge' => 'users#merge_action'
  match 'users/inactive' => 'users#inactive', via: [:get, :post]
  get 'users/active_cardholders' => 'users#active_cardholders', as: :users_active_cardholders

  resources :users do
    get 'email' => 'users#compose_email', :as => "compose_email"
    post 'email' => 'users#send_email'
    resources 'contracts', only: [:index]
  end
  post 'users/create' => 'users#create' # Use POST users/create instead of POST users to avoid devise conflict

  match 'cards/upload_all' => 'cards#upload_all', :as => :upload_all, via: [:get, :post]
  match 'cards/authorize/:id' => 'cards#authorize', :as => :authorize, via: [:get, :post]
  resources :cards
  match 'cards/:id/upload' => 'cards#upload', :as => :upload, via: [:get, :post]

  match 'space_api' => 'space_api#index', :as => :space_api, via: [:get, :post]
  match 'space_api/simple(.format)' => 'space_api#simple', :as => :space_api_simple, via: [:get, :post]
  get 'space_api/alert_if_not/:status' => 'space_api#alert_if_not_status', :as => :space_api_alert_if_not_status
  get 'space_api/access' => 'space_api#access', :as => :space_api_access
  post 'space_api/access' => 'space_api#access_post'

  match 'door_logs' => 'door_logs#index', :as => :door_logs, via: [:get, :post]
  match 'door_logs/download' => 'door_logs#download', :as => :download, via: [:get, :post]
  match 'door_logs/auto_download' => 'door_logs#auto_download', :as => :auto_download, via: [:get, :post]

  match 'macs/scan' => 'macs#scan', via: [:get, :post]
  match 'macs/import' => 'macs#import', via: [:get, :post]
  match 'macs/history' => 'macs#history', via: [:get, :post]
  resources :macs
  resources :mac_logs

  resources :settings, :only => [:index, :edit, :update]

  resources :audit_events, only: [:index]

  # API routes
  namespace :api do
    namespace :v1 do
      # Authentication
      post 'login' => 'auth#login'
      get 'login' => 'auth#login_method_error'
      delete 'logout' => 'auth#logout'
      get 'status' => 'auth#status'

      # Door Control
      get 'doors/status' => 'doors#status'
      post 'doors/control' => 'doors#control'
    end
  end

  # The lab calendar (from the public Google Calendar feed) and the week card
  # that other pages load into a Turbo Frame.
  get 'calendar' => 'calendar#index', :as => :calendar
  get 'calendar/week' => 'calendar#week', :as => :calendar_week

  # Aggregate charts for the board and the treasurer.
  get 'analytics' => 'analytics#index', :as => :analytics
  get 'laser' => 'laser#show', :as => :laser
  get 'analytics/section' => 'analytics#section', :as => :analytics_section

  # Who opens the lab most, for any signed-in member.
  get 'door_leaderboard' => 'door_leaderboard#index', :as => :door_leaderboard

  # Devices at the lab that the site can drive. One for now: the window sign.
  get 'devices' => 'devices#index', :as => :devices
  scope 'devices/marquee', controller: 'marquee', as: 'marquee' do
    get '/' => :show, :as => ''
    get 'panel' => :panel
    get 'rotation' => :rotation
    post 'message' => :message
    post 'preset' => :preset
    post 'brightness' => :brightness
    patch 'rotation' => :update_rotation, :as => 'update_rotation'
    post 'poll' => :poll
    post 'restart' => :restart
  end

  # Event requests (docs/event-requests.md). Proposing is public: anyone can
  # ask, member or not. The status link carries a long random token.
  scope 'events', controller: 'event_proposals' do
    get 'propose' => :new, :as => :new_event_proposal
    post 'propose' => :create, :as => :event_proposals
    get 'propose/sent' => :sent, :as => :event_proposal_sent
    get 'requests/:token' => :show, :as => :event_proposal
    get 'requests/:token/edit' => :edit, :as => :edit_event_proposal
    patch 'requests/:token' => :update
    post 'requests/:token/reply' => :reply, :as => :reply_event_proposal
    post 'requests/:token/withdraw' => :withdraw, :as => :withdraw_event_proposal
  end
  # The reviewers' queue.
  resources :event_requests, only: [:index, :show, :edit, :update] do
    member do
      post :take
      post :release
      post :checklist
      post :note
      post :message
      post :approve
      post :decline
      post :publish
      post :reopen
    end
  end

  match 'more_info' => 'home#more_info', via: [:get, :post]
  root :to => "home#index"
end
