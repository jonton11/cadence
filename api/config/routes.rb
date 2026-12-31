Rails.application.routes.draw do
  get "health", to: "api/v1/health#show"

  namespace :api do
    namespace :v1 do
      resource :device_session, only: :destroy
      resource :session, only: %i[show create destroy]
      resources :activities, only: %i[index show create]
      resources :exercises, only: %i[index show create update] do
        post :offline, on: :collection
      end
      resources :health_metrics, only: %i[index create] do
        get :daily, on: :collection
        get :nutrition, on: :collection
        post :changes, on: :collection
      end
      resources :routines, only: %i[index show create update] do
        post :offline, on: :collection
      end
      resources :routine_sessions, only: %i[index show create update]
      resources :routine_session_items, only: %i[update]
      resources :workout_templates, only: %i[index show create update] do
        post :offline, on: :collection
        patch :reorder, on: :collection
      end
      resources :workout_template_exercise_options, only: %i[create]
      resource :workout_suggestion, only: :show
      resources :workout_sessions, only: %i[index create show update]
      resources :workout_session_exercises, only: %i[update]
      resources :workout_session_sets, only: %i[update]
      get "health", to: "health#show"
    end
  end

  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Defines the root path route ("/")
  # root "posts#index"
end
