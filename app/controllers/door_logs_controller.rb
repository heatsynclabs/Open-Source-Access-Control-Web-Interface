class DoorLogsController < ApplicationController
  authorize_resource :except => :auto_download
  before_action :authenticate_user!, :except => :auto_download

  # GET /door_logs
  # GET /door_logs.json
  def index
    # optional type filter; defaults to 'all' (everything but alarm/system noise)
    @door_log_type = DoorLog.valid_type?(params[:type]) ? params[:type] : 'all'
    @hide_automatic = params[:hide_automatic] == "1"
    # One member's door activity (their name was clicked), or everyone's.
    @person = User.find_by(id: params[:user_id]) if params[:user_id].present?
    @door_logs = DoorLog.by_type(@door_log_type)
    if @person
      @door_logs = @door_logs.for_member(@person)
      @person_stats = MemberDoorStats.new(@person)
    elsif @hide_automatic
      @door_logs = @door_logs.without_automatic_locking
    end
    # Newest first, ties by id, so a card's two halves stay next to each other.
    @door_logs = @door_logs.order(created_at: :desc, id: :desc).limit(3000)


    begin
      @start_date = DateTime.parse(params[:start])
      @end_date = DateTime.parse(params[:end])
    rescue
      @start_date = DateTime.now - 2.weeks
      @end_date = DateTime.now
    end

    @door_logs_by_hour = DoorLog.where("created_at > ? AND created_at < ? AND (key = ? OR key = ?)", @start_date, @end_date,"door_1_locked","door_2_locked").order("created_at ASC").group_by(&:key)
    @door_log_graph = [
      @door_logs_by_hour["door_1_locked"].to_a.map{|d| [d.created_at.to_time.to_i*1000, 1^d.data.to_i]}, # use XOR to invert 1 into 0 and vice versa
      @door_logs_by_hour["door_2_locked"].to_a.map{|d| [d.created_at.to_time.to_i*1000, 1^d.data.to_i]}
    ]

    #  @door_logs_by_hour.each do |door_log|
    #    # Add one computer for activate, subtract one for deactivate
    #    if door_log.data == 1
    #
    #    elsif door_log.data == 0
    #      mac_running_balance -= 1
    #    end

    #    @door_log_graph << [time.to_time.to_i*1000,mac_running_balance]
    #  end



    respond_to do |format|
      format.html # index.html.erb
      format.json { render :json => @door_logs }
    end
  end

  # GET /door_logs/download
  def download
    @results = DoorLog.download_from_door

    respond_to do |format|
      format.html # show.html.erb
      format.json { render :json => @results }
    end
  end

  # GET /door_logs/auto_download
  def auto_download
    # Only the scheduled task inside the container may run the import: it curls
    # localhost:3000. Anything arriving through the proxy is refused.
    unless request.local?
      Rails.logger.warn("Door log import refused: not a local request (#{request.remote_addr})")
      return render(plain: "Forbidden", status: :forbidden)
    end

    unless DoorBoard.jobs_enabled?
      Rails.logger.info("Door log import skipped: DOOR_JOBS=off")
      return render(plain: DoorBoard::JOBS_OFF_MESSAGE, status: :forbidden)
    end

    @results = DoorLog.download_from_door
    @status = DoorLog.download_status # for space_api

    respond_to do |format|
      format.html # show.html.erb
      format.json { render :json => @results }
    end
  end

  private

  def door_log_params
    params.require(:door_log).permit(:data, :key)
  end
end
