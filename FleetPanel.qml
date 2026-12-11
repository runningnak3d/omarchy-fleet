import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Fleet panel — one section per engine, one row per container or VM, live
// CPU/RAM while open, expandable details, multi-select bulk actions, and
// terminal-hosted consoles/shells/logs. Every dynamic text is PlainText.
PopupCard {
  id: panel

  property var fleet: null
  readonly property var engines: fleet ? fleet.engines : []
  property int filterMode: 0 // 0 all · 1 running · 2 stopped · 3 problems
  property string query: ""
  property var expandedKeys: ({})
  property var selectedKeys: ({})
  property string armedKey: ""
  // Owned by BarWidget (engines report failures there); shown here.
  property string actionError: fleet ? fleet.actionError : ""

  // Palette on the popup's own tokens, mixed for the quiet parts.
  readonly property color fg: Commons.Color.popups.text
  readonly property color dim: Util.mix(Commons.Color.popups.text, Commons.Color.popups.background, 0.5)
  readonly property color bad: Commons.Color.urgent
  readonly property color ok: Commons.Color.accent

  // PopupCard's default property only takes visual items, so the catalog
  // lives here as a property rather than a child object.
  readonly property Commons.Translations strings: Commons.Translations {
    directory: Qt.resolvedUrl("i18n")
  }

  function fmt(value, decimals) {
    return Commons.I18n.formatNumber(value, decimals)
  }

  readonly property string filterName: ["all", "running", "stopped", "problems"][filterMode]

  // Engine sections in the BarWidget's fixed order, filtered and searched.
  readonly property var sections: {
    var out = []
    var list = panel.engines
    for (var i = 0; i < list.length; i++) {
      var engine = list[i]
      if (!engine.available || !engine.wanted) continue
      if (engine.status === "absent") continue
      if (engine.engineId === "podman" && panel.fleet && panel.fleet.podmanMirrorsDocker) continue
      out.push({
        engine: engine,
        records: Model.filterInstances(engine.instances, panel.filterName, panel.query)
      })
    }
    return out
  }

  readonly property int selectedCount: Object.keys(selectedKeys).length

  property Timer armClear: Timer {
    interval: 3500
    onTriggered: panel.armedKey = ""
  }

  function keyOf(engineId, name) {
    return engineId + "\t" + name
  }

  function engineById(engineId) {
    var list = panel.engines
    for (var i = 0; i < list.length; i++) {
      if (list[i].engineId === engineId) return list[i]
    }
    return null
  }

  function toggleKey(map, key) {
    var copy = {}
    for (var k in map) copy[k] = map[k]
    if (copy[key]) delete copy[key]
    else copy[key] = true
    return copy
  }

  function toggleExpanded(key) {
    expandedKeys = toggleKey(expandedKeys, key)
  }

  function toggleSelected(key) {
    selectedKeys = toggleKey(selectedKeys, key)
  }

  // Destructive actions arm on the first click and run on the second, so a
  // stray click can never remove a container or kill a VM.
  function armedAction(key, action, engine, name) {
    var armedKey = key + ":" + action
    if (panel.armedKey === armedKey) {
      panel.armedKey = ""
      engine.act(name, action)
    } else {
      panel.armedKey = armedKey
      armClear.restart()
    }
  }

  function actOnSelected(action) {
    for (var key in selectedKeys) {
      var parts = key.split("\t")
      if (parts.length !== 2) continue
      var engine = engineById(parts[0])
      if (engine) engine.act(parts[1], action)
    }
  }

  function primaryActions(engine, rec) {
    var actions = []
    var id = engine.engineId
    if (rec.state === "running") {
      actions.push("stop")
      if (id !== "machined") actions.push("restart")
    } else if (rec.state === "paused") {
      if (id === "docker" || id === "podman") actions.push("unpause")
      else if (id === "libvirt") actions.push("resume")
      else actions.push("stop")
    } else if (rec.state === "stopped") {
      if (id !== "machined") actions.push("start")
    } else if (rec.state === "other") {
      if (id !== "machined") actions.push("start")
    }
    return actions
  }

  function actionGlyph(action) {
    var glyphs = {
      "start": "󰐊",
      "stop": "󰓛",
      "restart": "󰜉",
      "pause": "󰏤",
      "unpause": "󰐊",
      "resume": "󰐊",
      "forceStop": "󰐥",
      "remove": "󰆴"
    }
    return glyphs[action] || "󰐊"
  }

  function actionLabel(action) {
    return strings.t("action." + action)
  }

  function stateColor(rec) {
    if (Model.isProblem(rec)) return bad
    if (rec.state === "running") return ok
    return dim
  }

  function stateGlyph(rec) {
    if (Model.isProblem(rec)) return "󰀦"
    if (rec.state === "running") return "󰝥"
    if (rec.state === "paused") return "󰏤"
    if (rec.state === "restarting") return "󰜉"
    return "󰝥"
  }

  function statsText(engine, rec) {
    if (rec.state !== "running") return ""
    var stat = engine.stats ? engine.stats[rec.name] : null
    if (!stat) return ""
    return strings.t("row.stats")
      .arg(Model.formatPct(stat.cpuPct, fmt))
      .arg(Model.formatBytes(stat.memUsed, fmt))
  }

  function detailLines(engine, rec) {
    var lines = []
    if (rec.detail) lines.push({ label: strings.t("row.detail.image"), value: rec.detail })
    if (rec.os) lines.push({ label: strings.t("row.detail.os"), value: rec.os })
    if (rec.id) lines.push({ label: strings.t("row.detail.id"), value: rec.id })
    if (rec.addresses && rec.addresses.length > 0) {
      lines.push({ label: strings.t("row.detail.address"), value: rec.addresses.join(", ") })
    }
    if (rec.pid > 0) lines.push({ label: strings.t("row.detail.pid"), value: fmt(rec.pid, 0) })
    if (rec.processes > 0) {
      lines.push({ label: strings.t("row.detail.processes"), value: fmt(rec.processes, 0) })
    }
    if (rec.exitCode !== undefined) {
      lines.push({ label: strings.t("row.detail.exit"), value: fmt(rec.exitCode, 0) })
    }
    if (rec.stateText) lines.push({ label: strings.t("row.detail.state"), value: rec.stateText })
    return lines
  }

  function launchTerminal(argv) {
    if (fleet) fleet.launchTerminal(argv)
  }

  function launchDetached(argv) {
    if (fleet) fleet.launchDetached(argv)
  }

  function openPort(port) {
    launchDetached(["xdg-open", "http://127.0.0.1:" + port])
  }

  contentWidth: fittedContentWidth(Style.space(480))
  contentHeight: fittedContentHeight(mainCol.implicitHeight)

  readonly property real maxBodyHeight: Math.max(Style.space(140), availableCardHeight - Style.space(200))

  Column {
    id: mainCol
    anchors.fill: parent
    spacing: Style.space(8)

    // ---- Header: title, live totals, host line, lock + refresh ----
    Item {
      width: parent.width
      height: Math.max(titleText.height, headerButtons.height)

      Text {
        id: titleText
        textFormat: Text.PlainText
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: strings.t("panel.title")
        color: panel.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }

      Column {
        anchors.left: titleText.right
        anchors.leftMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        spacing: 1

        Text {
          textFormat: Text.PlainText
          visible: text !== ""
          text: panel.fleet && panel.fleet.totalCount > 0
            ? strings.t("panel.summary")
              .arg(fmt(panel.fleet.totalRunning, 0))
              .arg(Model.formatPct(panel.fleet.totalCpuPct, fmt))
              .arg(Model.formatBytes(panel.fleet.totalMemUsed, fmt) + " / " + Model.formatBytes(panel.fleet.hostMemTotal, fmt))
            : ""
          color: panel.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        Text {
          textFormat: Text.PlainText
          visible: text !== ""
          text: panel.fleet && panel.fleet.hostSampled
            ? strings.t("panel.host")
              .arg(Model.formatPct(panel.fleet.hostCpuPct, fmt))
              .arg(Model.formatBytes(panel.fleet.hostMemUsed, fmt) + " / " + Model.formatBytes(panel.fleet.hostMemTotal, fmt))
            : ""
          color: panel.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      Row {
        id: headerButtons
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(6)

        Button {
          iconText: "󰌾"
          foreground: panel.fg
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY
          active: panel.fleet ? panel.fleet.readOnly : false
          onClicked: if (panel.fleet) panel.fleet.toggleReadOnly()
        }

        Button {
          iconText: "󰐔"
          foreground: panel.fg
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY
          tooltipText: strings.t("panel.refresh")
          onClicked: if (panel.fleet) panel.fleet.refreshAll(true)
        }
      }
    }

    // ---- Filters and search ----
    Item {
      width: parent.width
      height: Math.max(filterChips.height, searchBox.height)

      ButtonGroup {
        id: filterChips
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        foreground: panel.fg
        background: Commons.Color.popups.background
        accent: panel.ok
        fontSize: Style.font.bodySmall
        value: panel.filterName
        options: [
          { value: "all", label: strings.t("filter.all") },
          { value: "running", label: strings.t("filter.running") },
          { value: "stopped", label: strings.t("filter.stopped") },
          { value: "problems", label: strings.t("filter.problems") }
        ]
        onChanged: function(value) {
          panel.filterMode = ["all", "running", "stopped", "problems"].indexOf(value)
        }
      }

      BorderSurface {
        id: searchBox
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(150)
        height: Style.spacing.controlHeight
        radius: Style.spacing.labelGap
        color: "transparent"
        borderSpec: Border.controlSpec("normal", panel.fg, panel.ok)

        Row {
          anchors.fill: parent
          anchors.leftMargin: Style.space(6)
          anchors.rightMargin: Style.space(6)
          spacing: Style.space(4)

          Text {
            textFormat: Text.PlainText
            text: "󰍉"
            color: panel.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            anchors.verticalCenter: parent.verticalCenter
          }

          FilterInput {
            id: searchInput
            width: parent.width - Style.space(28)
            anchors.verticalCenter: parent.verticalCenter
            color: panel.fg
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            text: panel.query
            onTextChanged: panel.query = text
            onActiveFocusChanged: if (activeFocus) selectAll()
          }
        }
      }
    }

    PanelSeparator { foreground: panel.fg }

    // ---- Body: engine sections ----
    Flickable {
      id: body
      width: parent.width
      height: Math.min(contentHeight, panel.maxBodyHeight)
      contentHeight: sectionsCol.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds

      Column {
        id: sectionsCol
        width: body.width
        spacing: Style.space(10)

        Repeater {
          model: panel.sections

          Column {
            id: sec
            required property var modelData
            readonly property var engine: modelData.engine
            readonly property var records: modelData.records
            width: parent.width
            spacing: Style.space(4)

            Row {
              width: parent.width
              spacing: Style.space(6)

              Text {
                textFormat: Text.PlainText
                text: sec.engine.glyph
                color: panel.fg
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                textFormat: Text.PlainText
                text: sec.engine.title
                color: panel.fg
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
                font.bold: true
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                textFormat: Text.PlainText
                visible: sec.engine.status === "ok"
                text: fmt(sec.engineSummary.running, 0) + "/" + fmt(sec.records.length, 0)
                color: panel.dim
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                textFormat: Text.PlainText
                visible: sec.engine.status !== "ok"
                text: sec.engine.status === "denied"
                  ? strings.t("engine.denied")
                  : strings.t("engine.error")
                color: sec.engine.status === "denied" ? panel.bad : panel.dim
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            readonly property var engineSummary: Model.engineSummary(sec.engine.instances, sec.engine.stats)

            Text {
              textFormat: Text.PlainText
              visible: sec.engine.status === "denied" && sec.engine.engineId === "docker"
              width: parent.width
              wrapMode: Text.WordWrap
              text: strings.t("engine.dockerDeniedHint")
              color: panel.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Text {
              textFormat: Text.PlainText
              visible: sec.engine.status === "denied" && sec.engine.engineId === "podman"
              width: parent.width
              wrapMode: Text.WordWrap
              text: strings.t("engine.podmanHint")
              color: panel.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Text {
              textFormat: Text.PlainText
              visible: sec.engine.status === "denied" && sec.engine.engineId === "machined"
              width: parent.width
              wrapMode: Text.WordWrap
              text: strings.t("engine.machinedHint")
              color: panel.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Column {
              width: parent.width
              spacing: Style.space(2)

              Repeater {
                model: sec.records

                Column {
                  id: row
                  required property var modelData
                  readonly property var rec: modelData
                  readonly property var engine: sec.engine
                  readonly property string key: panel.keyOf(engine.engineId, rec.name)
                  readonly property bool expanded: panel.expandedKeys[key] === true
                  readonly property bool checked: panel.selectedKeys[key] === true
                  width: parent.width
                  spacing: Style.space(3)

                  Item {
                    id: rowMain
                    width: parent.width
                    height: Style.space(26)

                    MouseArea {
                      anchors.fill: parent
                      onClicked: panel.toggleExpanded(row.key)
                    }

                    Row {
                      id: leftCluster
                      anchors.left: parent.left
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(6)

                      Item {
                        width: Style.space(14)
                        height: Style.space(14)
                        anchors.verticalCenter: parent.verticalCenter

                        BorderSurface {
                          anchors.fill: parent
                          radius: Style.spacing.labelGap
                          color: row.checked
                            ? Style.selectedFillFor(panel.fg, panel.ok)
                            : "transparent"
                          borderSpec: Border.controlSpec("normal", panel.fg, panel.ok)

                          Text {
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            visible: row.checked
                            text: "󰄬"
                            color: panel.ok
                            font.family: Style.font.family
                            font.pixelSize: Style.font.bodySmall
                          }
                        }

                        MouseArea {
                          anchors.fill: parent
                          onClicked: panel.toggleSelected(row.key)
                        }
                      }

                      Text {
                        textFormat: Text.PlainText
                        width: Style.space(14)
                        horizontalAlignment: Text.AlignHCenter
                        text: panel.stateGlyph(row.rec)
                        color: panel.stateColor(row.rec)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.bodySmall
                        anchors.verticalCenter: parent.verticalCenter
                      }

                      Text {
                        textFormat: Text.PlainText
                        width: Style.space(14)
                        horizontalAlignment: Text.AlignHCenter
                        text: row.rec.kind === "vm" ? "󰘚" : "󰆦"
                        color: panel.dim
                        font.family: Style.font.family
                        font.pixelSize: Style.font.bodySmall
                        anchors.verticalCenter: parent.verticalCenter
                      }
                    }

                    Text {
                      id: nameText
                      textFormat: Text.PlainText
                      anchors.left: leftCluster.right
                      anchors.leftMargin: Style.space(8)
                      anchors.right: rightCluster.left
                      anchors.rightMargin: Style.space(8)
                      anchors.verticalCenter: parent.verticalCenter
                      text: row.rec.name
                      color: row.rec.state === "running" ? panel.fg : panel.dim
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: row.rec.state === "running"
                      elide: Text.ElideRight
                    }

                    Row {
                      id: rightCluster
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(4)

                      Text {
                        textFormat: Text.PlainText
                        width: Style.space(160)
                        horizontalAlignment: Text.AlignRight
                        elide: Text.ElideRight
                        visible: text !== ""
                        text: panel.statsText(row.engine, row.rec)
                        color: panel.dim
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        anchors.verticalCenter: parent.verticalCenter
                      }

                      Repeater {
                        model: panel.primaryActions(row.engine, row.rec)

                        Button {
                          required property var modelData
                          iconText: panel.actionGlyph(modelData)
                          tooltipText: panel.actionLabel(modelData)
                          foreground: panel.fg
                          horizontalPadding: Style.space(5)
                          verticalPadding: Style.space(3)
                          fontSize: Style.font.bodySmall
                          enabled: panel.fleet ? !panel.fleet.readOnly : false
                          opacity: enabled ? 1 : 0.35
                          onClicked: row.engine.act(row.rec.name, modelData)
                        }
                      }
                    }
                  }

                  // ---- Expanded details ----
                  Item {
                    visible: row.expanded
                    width: parent.width
                    height: row.expanded ? detailsCol.implicitHeight : 0

                    Column {
                      id: detailsCol
                      anchors.left: parent.left
                      anchors.leftMargin: Style.space(42)
                      anchors.right: parent.right
                      spacing: Style.space(2)

                      Repeater {
                        model: panel.detailLines(row.engine, row.rec)

                        Row {
                          required property var modelData
                          spacing: Style.space(6)

                          Text {
                            textFormat: Text.PlainText
                            width: Style.space(90)
                            horizontalAlignment: Text.AlignRight
                            text: parent.modelData.label
                            color: panel.dim
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                          }

                          Text {
                            textFormat: Text.PlainText
                            width: detailsCol.width - Style.space(100)
                            elide: Text.ElideMiddle
                            text: parent.modelData.value
                            color: panel.fg
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                          }
                        }
                      }

                      // Published ports, clickable for Docker/Podman.
                      Row {
                        visible: row.engine.engineId === "docker" || row.engine.engineId === "podman"
                        spacing: Style.space(6)

                        Text {
                          textFormat: Text.PlainText
                          width: Style.space(90)
                          horizontalAlignment: Text.AlignRight
                          text: strings.t("row.detail.ports")
                          color: panel.dim
                          font.family: Style.font.family
                          font.pixelSize: Style.font.caption
                        }

                        Repeater {
                          model: row.rec.ports

                          Button {
                            required property var modelData
                            text: "127.0.0.1:" + modelData
                            foreground: panel.fg
                            horizontalPadding: Style.space(6)
                            verticalPadding: Style.space(2)
                            fontSize: Style.font.caption
                            onClicked: panel.openPort(modelData)
                          }
                        }
                      }

                      // Secondary actions: consoles, shells, logs, displays,
                      // and the destructive ones behind arm-confirm.
                      Row {
                        spacing: Style.space(6)

                        Item { width: Style.space(96); height: 1 }

                        Button {
                          visible: row.engine.consoleCommand(row.rec.name) !== null
                          text: strings.t("action.console")
                          foreground: panel.fg
                          horizontalPadding: Style.space(6)
                          verticalPadding: Style.space(2)
                          fontSize: Style.font.caption
                          enabled: panel.fleet ? !panel.fleet.readOnly : false
                          opacity: enabled ? 1 : 0.35
                          onClicked: panel.launchTerminal(row.engine.consoleCommand(row.rec.name))
                        }

                        Button {
                          visible: row.engine.shellCommand(row.rec.name) !== null
                          text: strings.t("action.shell")
                          foreground: panel.fg
                          horizontalPadding: Style.space(6)
                          verticalPadding: Style.space(2)
                          fontSize: Style.font.caption
                          enabled: panel.fleet ? !panel.fleet.readOnly : false
                          opacity: enabled ? 1 : 0.35
                          onClicked: panel.launchTerminal(row.engine.shellCommand(row.rec.name))
                        }

                        Button {
                          visible: row.engine.logsCommand(row.rec.name) !== null
                          text: strings.t("action.logs")
                          foreground: panel.fg
                          horizontalPadding: Style.space(6)
                          verticalPadding: Style.space(2)
                          fontSize: Style.font.caption
                          onClicked: panel.launchTerminal(row.engine.logsCommand(row.rec.name))
                        }

                        Button {
                          visible: row.engine.hasViewer ? row.engine.displayCommand(row.rec.name) !== null : false
                          text: strings.t("action.display")
                          foreground: panel.fg
                          horizontalPadding: Style.space(6)
                          verticalPadding: Style.space(2)
                          fontSize: Style.font.caption
                          onClicked: panel.launchDetached(row.engine.displayCommand(row.rec.name))
                        }

                        Button {
                          visible: (row.engine.engineId === "docker" || row.engine.engineId === "podman")
                            && row.rec.state === "running"
                          text: strings.t("action.pause")
                          foreground: panel.fg
                          horizontalPadding: Style.space(6)
                          verticalPadding: Style.space(2)
                          fontSize: Style.font.caption
                          enabled: panel.fleet ? !panel.fleet.readOnly : false
                          opacity: enabled ? 1 : 0.35
                          onClicked: row.engine.act(row.rec.name, "pause")
                        }

                        Button {
                          visible: row.engine.engineId === "libvirt" && row.rec.state === "running"
                          text: strings.t("action.forceStop")
                          foreground: panel.fg
                          horizontalPadding: Style.space(6)
                          verticalPadding: Style.space(2)
                          fontSize: Style.font.caption
                          active: panel.armedKey === row.key + ":forceStop"
                          enabled: panel.fleet ? !panel.fleet.readOnly : false
                          opacity: enabled ? 1 : 0.35
                          onClicked: panel.armedAction(row.key, "forceStop", row.engine, row.rec.name)
                        }

                        Button {
                          visible: (row.engine.engineId === "docker" || row.engine.engineId === "podman" || row.engine.engineId === "lxd")
                            && row.rec.state === "stopped"
                          text: panel.armedKey === row.key + ":remove"
                            ? strings.t("confirm.delete")
                            : strings.t("action.remove")
                          foreground: panel.armedKey === row.key + ":remove" ? panel.bad : panel.fg
                          active: panel.armedKey === row.key + ":remove"
                          horizontalPadding: Style.space(6)
                          verticalPadding: Style.space(2)
                          fontSize: Style.font.caption
                          enabled: panel.fleet ? !panel.fleet.readOnly : false
                          opacity: enabled ? 1 : 0.35
                          onClicked: {
                            var action = (row.engine.engineId === "lxd") ? "delete" : "remove"
                            panel.armedAction(row.key, action, row.engine, row.rec.name)
                          }
                        }
                      }
                    }
                  }
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: sec.records.length === 0 && sec.engine.status === "ok"
              text: strings.t("engine.empty")
              color: panel.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              leftPadding: Style.space(28)
            }
          }
        }

        // ---- Nothing at all ----
        Column {
          visible: panel.sections.length === 0
          width: parent.width
          spacing: Style.space(4)

          Text {
            textFormat: Text.PlainText
            text: strings.t("panel.noEngines")
            color: panel.fg
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            wrapMode: Text.WordWrap
            text: strings.t("panel.noEnginesHint")
            color: panel.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }
      }
    }

    // ---- Selection command bar ----
    Row {
      visible: panel.selectedCount > 0
      width: parent.width
      spacing: Style.space(6)

      Text {
        textFormat: Text.PlainText
        text: strings.tn("selection.count", panel.selectedCount).arg(fmt(panel.selectedCount, 0))
        color: panel.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
        anchors.verticalCenter: parent.verticalCenter
      }

      Item { width: Style.space(4); height: 1 }

      Button {
        text: strings.t("selection.start")
        foreground: panel.fg
        horizontalPadding: Style.spacing.controlPaddingX
        verticalPadding: Style.space(3)
        fontSize: Style.font.bodySmall
        enabled: panel.fleet ? !panel.fleet.readOnly : false
        opacity: enabled ? 1 : 0.35
        onClicked: panel.actOnSelected("start")
      }

      Button {
        text: strings.t("selection.stop")
        foreground: panel.fg
        horizontalPadding: Style.spacing.controlPaddingX
        verticalPadding: Style.space(3)
        fontSize: Style.font.bodySmall
        enabled: panel.fleet ? !panel.fleet.readOnly : false
        opacity: enabled ? 1 : 0.35
        onClicked: panel.actOnSelected("stop")
      }

      Button {
        text: strings.t("selection.restart")
        foreground: panel.fg
        horizontalPadding: Style.spacing.controlPaddingX
        verticalPadding: Style.space(3)
        fontSize: Style.font.bodySmall
        enabled: panel.fleet ? !panel.fleet.readOnly : false
        opacity: enabled ? 1 : 0.35
        onClicked: panel.actOnSelected("restart")
      }

      Item { width: parent.width - Style.space(360); height: 1 }

      Button {
        text: strings.t("selection.clear")
        foreground: panel.dim
        horizontalPadding: Style.spacing.controlPaddingX
        verticalPadding: Style.space(3)
        fontSize: Style.font.bodySmall
        onClicked: panel.selectedKeys = ({})
      }
    }

    // ---- Transient action error ----
    Row {
      visible: panel.actionError !== ""
      width: parent.width
      spacing: Style.space(6)

      Text {
        textFormat: Text.PlainText
        text: "󰀦"
        color: panel.bad
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        textFormat: Text.PlainText
        width: parent.width - Style.space(26)
        elide: Text.ElideRight
        text: panel.actionError
        color: panel.bad
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        anchors.verticalCenter: parent.verticalCenter
      }
    }

    Text {
      textFormat: Text.PlainText
      visible: panel.fleet ? panel.fleet.readOnly : false
      text: strings.t("panel.readOnly")
      color: panel.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
  }
}
