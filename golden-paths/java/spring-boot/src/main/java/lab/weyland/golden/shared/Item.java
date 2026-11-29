// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/Item.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import java.util.List;

/**
 * An item of the deep contract v2 (B163; shared by every JVM golden path, B263): what the store holds. Each framework
 * validates a request with its own idiom (Bean Validation, Hibernate Validator, kotlinx, circe, malli) and hands the
 * store already-valid values.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh); edit the source.
 */
public record Item(long id, String name, List<String> tags) {
    public Item {
        tags = List.copyOf(tags);
    }

    /** The item as JSON, for the event payload (no JSON library: the shared code depends on the JDK only). */
    public String toJson() {
        StringBuilder out = new StringBuilder("{\"id\":").append(id).append(",\"name\":").append(Json.string(name))
                .append(",\"tags\":[");
        for (int i = 0; i < tags.size(); i++) {
            out.append(i == 0 ? "" : ",").append(Json.string(tags.get(i)));
        }
        return out.append("]}").toString();
    }
}
