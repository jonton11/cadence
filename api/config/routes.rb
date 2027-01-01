Rails.application.routes.draw do
  get "health", to: "api/v1/health#show"

  namespace :api do
    namespace :v1 do
      resource :device_session, only: :destroy
      resource :session, only: %i[show create destroy]
      resources :activities, only: %i[index show create]
      resources :activity_imports, only: :create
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

  get "up" => "rails/health#show", as: :rails_health_check
end
