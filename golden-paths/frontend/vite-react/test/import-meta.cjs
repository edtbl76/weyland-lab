// A Babel plugin for the jest lane only (B269): react-router 8 is ES-modules-only and reads `import.meta.hot` (Vite's
// hot-reload hook), which Babel cannot compile into the CommonJS jest runs. Under jest there is no hot reload, so
// `import.meta` becomes an empty object and `import.meta.hot` is undefined, exactly as in a production build.
module.exports = function importMetaAsEmptyObject({ types: t }) {
  return {
    visitor: {
      MetaProperty(path) {
        if (path.node.meta.name === 'import' && path.node.property.name === 'meta') {
          path.replaceWith(t.objectExpression([]));
        }
      },
    },
  };
};
