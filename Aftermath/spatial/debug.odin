package spatial

import "core:log"

// Whether debug messages reach a logger: procedures compute their extra
// statistics only then (diagnostics go through context.logger, DESIGN.md §4).
debug_logging :: proc() -> bool {
	return context.logger.procedure != nil && context.logger.procedure != log.nil_logger_proc && context.logger.lowest_level <= .Debug
}
