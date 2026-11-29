package lab.weyland.golden;

import io.quarkus.jackson.ObjectMapperCustomizer;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.cfg.CoercionAction;
import com.fasterxml.jackson.databind.cfg.CoercionInputShape;
import com.fasterxml.jackson.databind.type.LogicalType;
import jakarta.enterprise.inject.Produces;
import jakarta.inject.Singleton;
import lab.weyland.golden.shared.Backends;
import lab.weyland.golden.shared.ItemStore;
import lab.weyland.golden.shared.Settings;

/** C6 + C7 as CDI producers (Quarkus's DI): the settings, the store, the access log, strict JSON binding. */
public class Producers {

    /** C6: validated once; Readiness touches it at startup, so an invalid GOLDEN_GREETING stops the service. */
    @Produces
    @Singleton
    Settings settings() {
        return Settings.fromEnv();
    }

    /** C7: in-memory unless GOLDEN_DATABASE_URL is set; opened and closed by Readiness (C8). */
    @Produces
    @Singleton
    ItemStore itemStore() {
        return Backends.fromEnv();
    }

    /** C4: one JSON line per request on stdout. */
    @Produces
    @Singleton
    AccessLog accessLog() {
        return AccessLog.stdout();
    }

    /** C2: strict binding: a JSON number is not coerced into a String (tags: [1] is a 422, as on every path). */
    @Singleton
    static class StrictText implements ObjectMapperCustomizer {
        @Override
        public void customize(ObjectMapper mapper) {
            mapper.coercionConfigFor(LogicalType.Textual)
                    .setCoercion(CoercionInputShape.Integer, CoercionAction.Fail)
                    .setCoercion(CoercionInputShape.Float, CoercionAction.Fail)
                    .setCoercion(CoercionInputShape.Boolean, CoercionAction.Fail);
        }
    }
}
