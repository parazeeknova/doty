import QtQuick

QtObject {
    required property var catalog
    required property var state

    readonly property var items: visibleItems(catalog)

    function visibleItems(entries) {
        const result = [];
        for (const entry of entries) {
            const enabled = entry.when.every(condition => condition.startsWith("!") ? state[condition.substring(1)] !== true : state[condition] === true);
            if (!enabled)
                continue;
            const item = Object.assign({}, entry);
            if (entry.children) {
                item.children = visibleItems(entry.children);
                if (!item.children.length)
                    continue;
            }
            if (entry.toggle)
                item.hint = state[entry.toggle] ? "On" : "Off";
            else if (entry.current_bar && state.barMode === entry.current_bar)
                item.hint = "Current";
            result.push(item);
        }
        return result;
    }

    function findScope(actions, scope) {
        for (const action of actions) {
            if (action.scope === scope)
                return action;
            const child = action.children && findScope(action.children, scope);
            if (child)
                return child;
        }
        return null;
    }

    function parentScope(actions, scope, parent) {
        for (const action of actions) {
            if (action.scope === scope)
                return parent || "root";
            const ancestor = action.children && parentScope(action.children, scope, action.scope);
            if (ancestor)
                return ancestor;
        }
        return "";
    }

    function leaves(actions) {
        const result = [];
        for (const action of actions) {
            if (action.children) {
                for (const child of leaves(action.children))
                    result.push(child);
            } else {
                result.push(action);
            }
        }
        return result;
    }

    function rows(actions, query) {
        const term = query.toLowerCase().trim();
        const words = term.split(/\s+/);
        const matches = term ? leaves(actions).map(action => {
            const label = action.label.toLowerCase();
            const details = [label, action.keywords, action.hint].join(" ").toLowerCase();
            const score = label === term ? 3 : label.startsWith(term) ? 2 : details.includes(term) ? 1 : 0;
            return {
                action,
                score,
                matches: words.every(word => details.includes(word))
            };
        }).filter(result => result.matches).sort((a, b) => b.score - a.score).map(result => result.action) : actions;
        return matches.map(action => ({
                    type: "action_mode",
                    data: action
                }));
    }
}
