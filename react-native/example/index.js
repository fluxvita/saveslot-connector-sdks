// First, before anything that uses the SDK: what connector-ts needs that React Native lacks.
import "./polyfills";

import { AppRegistry } from "react-native";
import App from "./App";
import { name as appName } from "./app.json";

AppRegistry.registerComponent(appName, () => App);
