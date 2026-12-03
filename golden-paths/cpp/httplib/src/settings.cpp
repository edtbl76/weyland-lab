// C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves.
#include <algorithm>
#include <cctype>
#include <cstdlib>

#include "golden.hpp"

namespace golden {

Settings settings_from_env() {
  Settings s;
  const char *greeting = std::getenv("GOLDEN_GREETING");
  s.greeting = greeting ? greeting : default_greeting;
  if (std::all_of(s.greeting.begin(), s.greeting.end(), [](unsigned char c) { return std::isspace(c); }))
    throw ConfigError(empty_greeting);
  const char *port_env = std::getenv("PORT");
  std::string port = port_env ? port_env : "8080";
  if (port.empty() || port.size() > 5 ||
      !std::all_of(port.begin(), port.end(), [](unsigned char c) { return std::isdigit(c); }) ||
      std::stol(port) < 1 || std::stol(port) > 65535)
    throw ConfigError(bad_port);
  s.port = static_cast<int>(std::stol(port));
  return s;
}

}  // namespace golden
