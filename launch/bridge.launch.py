"""Launch ros_gz_bridge for the modular drone simulation."""

from pathlib import Path

from launch import LaunchDescription
from launch.actions import DeclareLaunchArgument
from launch.substitutions import LaunchConfiguration
from launch_ros.actions import Node


def generate_launch_description() -> LaunchDescription:
    default_config = str(
        Path(__file__).resolve().parent.parent / "config" / "ros_gz_bridge.yaml"
    )

    config_arg = DeclareLaunchArgument(
        "config_file",
        default_value=default_config,
        description="Path to the ros_gz_bridge YAML configuration file.",
    )

    bridge_node = Node(
        package="ros_gz_bridge",
        executable="parameter_bridge",
        name="modular_drone_gz_bridge",
        output="screen",
        parameters=[
            {
                "config_file": LaunchConfiguration("config_file"),
                "use_sim_time": True,
            }
        ],
    )

    return LaunchDescription([config_arg, bridge_node])
