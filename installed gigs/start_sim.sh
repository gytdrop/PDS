#!/usr/bin/env bash
# ==============================================================================
# Drone Club - Optimized Autonomous PX4 + ROS 2 Simulation Stack Launcher
# Integrates Gazebo Harmonic, PX4 SITL, Micro XRCE-DDS Agent, and ROS 2
# ==============================================================================

set -eo pipefail

SESSION="drone_sim"
HEADLESS=false
LAUNCH_QGC=true
LAUNCH_BRIDGE=false
MODEL="gz_x500"
PID_DIR="${XDG_RUNTIME_DIR:-/tmp}/drone_sim_pids"

# ------------------------------------------------------------------------------
# Help & Usage
# ------------------------------------------------------------------------------
show_help() {
    cat << EOF
🛸 Drone Club Simulation Launcher (PX4 + ROS 2 Edition)

Usage: $(basename "$0") [OPTIONS]

Options:
  -h, --help         Show this help message and exit
  -s, --headless     Run Gazebo in headless mode (server physics only, no 3D GUI)
  --gui              Run Gazebo with interactive 3D GUI (default)
  -m, --model MODEL  PX4 SITL Gazebo model (default: gz_x500, options: gz_x500, gz_x500_depth, gz_x500_lidar, modular_drone)
  --bridge           Start ros_gz_bridge using config/ros_gz_bridge.yaml
  --no-qgc           Do not launch QGroundControl
  --kill, -k         Terminate all running simulation processes, agents, and tmux sessions
  --status           Display status of simulation background processes and network ports

Examples:
  ./start_sim.sh                        # Standard launch: MicroXRCEAgent + PX4 SITL + QGC
  ./start_sim.sh --headless --bridge    # Headless physics + MicroXRCEAgent + ros_gz_bridge
  ./start_sim.sh -m modular_drone       # Modular quadcopter assembly
  ./start_sim.sh --kill                 # Stop and cleanup simulation stack
EOF
}

# ------------------------------------------------------------------------------
# Process Status & Cleanup (Graceful SIGTERM, no indiscriminate pkill -9 -f)
# ------------------------------------------------------------------------------
kill_sim() {
    echo "🛑 Terminating Drone Club simulation processes..."
    tmux kill-session -t "$SESSION" 2>/dev/null || true

    # Terminate tracked background PIDs (e.g., QGC) gracefully first
    if [ -d "$PID_DIR" ]; then
        for pidfile in "$PID_DIR"/*.pid; do
            [ -f "$pidfile" ] || continue
            local pid
            pid="$(cat "$pidfile" 2>/dev/null || true)"
            if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
                kill -TERM "$pid" 2>/dev/null || true
            fi
            rm -f "$pidfile"
        done
    fi

    # Match exact process names only (never broad substring match like "px4")
    pkill -TERM -x "MicroXRCEAgent" 2>/dev/null || true
    pkill -TERM -x "px4" 2>/dev/null || true
    pkill -TERM -x "gz-sim-server" 2>/dev/null || true
    pkill -TERM -x "gz-sim-gui" 2>/dev/null || true
    sleep 1
    pkill -KILL -x "MicroXRCEAgent" 2>/dev/null || true
    pkill -KILL -x "px4" 2>/dev/null || true
    echo "✅ Simulation stack stopped and ports released."
}

show_status() {
    echo "======================================================"
    echo "🛸 Drone Club Simulation Process Status (PX4 + ROS 2):"
    echo "======================================================"
    local dds_pids=$(pgrep -x "MicroXRCEAgent" || true)
    local px4_pids=$(pgrep -x "px4" || true)
    local gz_pids=$(pgrep -x "gz-sim-server" || true)
    local qgc_pids=$(pgrep -i -f "qgroundcontrol" || true)
    local tmux_active=$(tmux has-session -t "$SESSION" 2>/dev/null && echo "Active" || echo "Inactive")

    echo "Tmux Session ($SESSION): $tmux_active"
    echo "Micro XRCE-DDS Agent:    ${dds_pids:-Not running}"
    echo "PX4 Autopilot SITL:      ${px4_pids:-Not running}"
    echo "Gazebo Sim:              ${gz_pids:-Not running}"
    echo "QGroundControl:          ${qgc_pids:-Not running}"
    echo "------------------------------------------------------"
    echo "Listening Ports Check:"
    ss -tulpn 2>/dev/null | grep -E "8888|14550|14540" || echo "No simulation ports currently bound."
    echo "======================================================"
}

# ------------------------------------------------------------------------------
# Parse CLI Arguments
# ------------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            show_help
            exit 0
            ;;
        -s|--headless)
            HEADLESS=true
            LAUNCH_QGC=false
            shift
            ;;
        --gui)
            HEADLESS=false
            shift
            ;;
        -m|--model)
            MODEL="$2"
            shift 2
            ;;
        --bridge)
            LAUNCH_BRIDGE=true
            shift
            ;;
        --no-qgc)
            LAUNCH_QGC=false
            shift
            ;;
        -k|--kill)
            kill_sim
            exit 0
            ;;
        --status)
            show_status
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            show_help
            exit 1
            ;;
    esac
done

# ------------------------------------------------------------------------------
# Environment Validation
# ------------------------------------------------------------------------------
export PATH="$HOME/.local/bin:$PATH"
export LD_LIBRARY_PATH="$HOME/.local/lib:${LD_LIBRARY_PATH:-}"

if ! command -v tmux &> /dev/null; then
    echo "❌ tmux is required for multi-pane execution."
    exit 1
fi

if ! command -v gz &> /dev/null; then
    echo "❌ Gazebo (gz) not found in PATH."
    exit 1
fi

if ! command -v MicroXRCEAgent &> /dev/null; then
    echo "⚠️ MicroXRCEAgent not found in PATH ($PATH)."
    echo "   Ensure Micro-XRCE-DDS-Agent is installed in ~/.local/bin or /usr/local/bin."
fi

# Clean up any lingering processes
kill_sim >/dev/null 2>&1 || true

echo "======================================================"
echo "🛸 Drone Club: Starting PX4 + ROS 2 Simulation Stack..."
echo "Model: $MODEL"
echo "Mode:  $([ "$HEADLESS" = true ] && echo "HEADLESS (Physics Server)" || echo "GUI (Interactive 3D)")"
echo "======================================================"

# Determine headless environment variable
HEADLESS_ENV=""
if [ "$HEADLESS" = true ]; then
    HEADLESS_ENV="HEADLESS=1"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROS2_WS="${ROS2_WS:-$HOME/px4_ros2_ws}"
PX4_DIR="${PX4_DIR:-$HOME/PX4-Autopilot}"

# Resolve SITL target and consistent spawn pose (override yaw via SPAWN_YAW env var)
SPAWN_YAW="${SPAWN_YAW:-0}"
SPAWN_POSE="0,0,0.24,0,0,${SPAWN_YAW}"
if [[ "$MODEL" == *"modular"* ]]; then
    SITL_TARGET="gz_modular_drone"
elif [[ "$MODEL" != gz_* ]]; then
    SITL_TARGET="gz_${MODEL}"
else
    SITL_TARGET="$MODEL"
fi

# Dynamically locate Bullet Featherstone physics plugin directory (Arch, Ubuntu x86_64/ARM64)
PHYSICS_PLUGIN_SO="$(find /usr/lib -name "libgz-physics-bullet-featherstone-plugin.so" 2>/dev/null | head -n 1 || true)"
PHYSICS_ENGINE_DIR="${GZ_SIM_PHYSICS_ENGINE_PATH:-$([ -n "$PHYSICS_PLUGIN_SO" ] && dirname "$PHYSICS_PLUGIN_SO" || echo "/usr/lib/gz-physics-7/engine-plugins")}"

# Safely escape dynamic values for tmux subshells (handles spaces & special chars)
mkdir -p "$PID_DIR"
ENV_FILE="$PID_DIR/sim_env.sh"
cat > "$ENV_FILE" <<EOF_ENV
export PATH=$(printf '%q' "$HOME/.local/bin"):\$PATH
export LD_LIBRARY_PATH=$(printf '%q' "$HOME/.local/lib"):\${LD_LIBRARY_PATH:-}
export DISPLAY=$(printf '%q' "${DISPLAY:-}")
export WAYLAND_DISPLAY=$(printf '%q' "${WAYLAND_DISPLAY:-}")
export XDG_RUNTIME_DIR=$(printf '%q' "${XDG_RUNTIME_DIR:-}")
export QT_QPA_PLATFORM=xcb
export GZ_SIM_PHYSICS_ENGINE_PATH=$(printf '%q' "$PHYSICS_ENGINE_DIR"):\${GZ_SIM_PHYSICS_ENGINE_PATH:-}
export PX4_GZ_PHYSICS_ENGINE=gz-physics-bullet-featherstone-plugin
export GZ_SIM_RESOURCE_PATH=$(printf '%q' "$PROJECT_DIR/Parts_library"):\${GZ_SIM_RESOURCE_PATH:-}
export SDF_PATH=$(printf '%q' "$PROJECT_DIR/Parts_library"):\${SDF_PATH:-}
export PX4_GZ_MODEL_POSE=$(printf '%q' "$SPAWN_POSE")
export PX4_GZ_FOLLOW=1
export PX4_GZ_FOLLOW_OFFSET_X=0.0
export PX4_GZ_FOLLOW_OFFSET_Y=2.5
export PX4_GZ_FOLLOW_OFFSET_Z=1.2
EOF_ENV

ENV_SOURCE="source $(printf '%q' "$ENV_FILE")"
BRIDGE_CMD=""
if [ "$LAUNCH_BRIDGE" = true ]; then
    BRIDGE_CMD=" && echo '[BRIDGE] Starting ros_gz_bridge...' && ros2 launch $(printf '%q' "$PROJECT_DIR/launch/bridge.launch.py")"
fi

# ------------------------------------------------------------------------------
# Create Structured Tmux Layout
# ------------------------------------------------------------------------------
# Layout:
# +---------------------------+---------------------------+
# |                           | Pane 1: PX4 SITL & Gazebo |
# | Pane 0: Micro XRCE Agent  | make px4_sitl $MODEL      |
# | (UDP 8888 uORB bridge)    +---------------------------+
# |                           | Pane 2: ROS 2 Autonomy    |
# |                           | (ros_gz_bridge / teleop)  |
# +---------------------------+---------------------------+

tmux set-environment -g DISPLAY "${DISPLAY:-}" 2>/dev/null || true
tmux set-environment -g WAYLAND_DISPLAY "${WAYLAND_DISPLAY:-}" 2>/dev/null || true
tmux set-environment -g XDG_RUNTIME_DIR "${XDG_RUNTIME_DIR:-}" 2>/dev/null || true

# 1. Pane 0: Launch Micro XRCE-DDS Agent
tmux new-session -d -s "$SESSION" -n "Simulation" \
    "bash -c '$ENV_SOURCE && echo \"[DDS] Starting Micro XRCE-DDS Agent on UDP port 8888...\" && MicroXRCEAgent udp4 -p 8888; exec bash'"

# 2. Pane 1: Launch PX4 SITL with Gazebo Harmonic
tmux split-window -h -t "$SESSION:0.0" \
    "bash -c '$ENV_SOURCE && sleep 2 && cd $(printf '%q' "$PX4_DIR") && echo \"[PX4] Launching SITL ($SITL_TARGET)...\" && $HEADLESS_ENV make px4_sitl $(printf '%q' "$SITL_TARGET"); exec bash'"

# 3. Pane 2: ROS 2 Autonomy Workspace Shell (optionally starts ros_gz_bridge)
tmux split-window -v -t "$SESSION:0.1" \
    "bash -c '$ENV_SOURCE && { cd $(printf '%q' "$ROS2_WS") 2>/dev/null || cd $(printf '%q' "$PROJECT_DIR"); } && echo \"======================================================\" && echo \"🛸 Drone Club ROS 2 Autonomy Shell Ready!\" && echo \"- Fly with Keyboard:   px4-teleop\" && echo \"- Start ROS 2 Bridge:  ros2 launch launch/bridge.launch.py\" && echo \"- Check live topics:   ros2 topic list\" && echo \"- Interactive shell:   ros2-shell\" && echo \"======================================================\"$BRIDGE_CMD; exec bash'"

# Adjust pane split proportions (40% left for DDS agent, 60% right for PX4 & ROS2)
tmux resize-pane -t "$SESSION:0.0" -x 40%

# 4. Launch QGroundControl as detached background GUI application if enabled
if [ "$LAUNCH_QGC" = true ] && [ -n "${DISPLAY:-$WAYLAND_DISPLAY}" ]; then
    if [ -x "$HOME/QGroundControl.AppImage" ]; then
        nohup setsid bash -c "$ENV_SOURCE && sleep 5 && exec $(printf '%q' "$HOME/QGroundControl.AppImage")" </dev/null >/tmp/qgc.log 2>&1 &
        echo $! > "$PID_DIR/qgc.pid"
        echo "📡 QGroundControl launched in background (PID $(cat "$PID_DIR/qgc.pid"))."
    else
        echo "⚠️ QGroundControl.AppImage not found at ~/QGroundControl.AppImage"
    fi
fi

echo "✅ Simulation successfully initialized!"
if [ -t 0 ] && [ "$TERM" != "dumb" ] && [ -n "$TERM" ]; then
    echo "Attaching to tmux session (Press 'Ctrl + B' then 'D' to detach)..."
    sleep 1
    tmux attach-session -t "$SESSION" || true
else
    echo "Launched in background. To attach to the simulation session, run:"
    echo "  tmux attach -t $SESSION"
fi
