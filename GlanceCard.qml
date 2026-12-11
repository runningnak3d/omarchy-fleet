import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Fleet glance — the passive hover card over the bar mark: every running
// instance with live CPU/RAM, busiest first, plus engine trouble lines and
// the host totals. triggerMode "hover" means no focus grab and no
// outside-click dismissal; BarWidget opens and closes it with pointer state
// (dwell to show, leave to hide), and a click on the mark still opens the
// full panel.
PopupCard {
  id: card

  property var fleet: null
  triggerMode: "hover"

  // The bar's popout coordinator asks the active popout to step aside when
  // another opens (the panel). Closing through glanceShown rather than an
  // imperative write to open is what keeps the open binding alive: without
  // this, opening the panel once would break the glance for the rest of the
  // session, because PopupCard.close() assigns open directly and destroys
  // its binding.
  function closeForPopoutSwitch() {
    if (fleet) fleet.glanceShown = false
  }

  readonly property color fg: Commons.Color.popups.text
  readonly property color dim: Util.mix(Commons.Color.popups.text, Commons.Color.popups.background, 0.5)

  readonly property Commons.Translations strings: Commons.Translations {
    directory: Qt.resolvedUrl("i18n")
  }

  function fmt(value, decimals) {
    return Commons.I18n.formatNumber(value, decimals)
  }

  function rowStats(row) {
    if (!row.hasStats) return strings.t("glance.pending")
    return strings.t("row.stats")
      .arg(Model.formatPct(row.cpuPct, fmt))
      .arg(Model.formatBytes(row.memUsed, fmt))
  }

  readonly property var glanceRows: fleet ? fleet.glanceRows : []
  readonly property var statusLines: fleet ? fleet.glanceStatusLines : []
  readonly property int stoppedCount: fleet ? Math.max(0, fleet.totalCount - fleet.totalRunning) : 0

  contentWidth: fittedContentWidth(Style.space(365))
  contentHeight: fittedContentHeight(col.implicitHeight)

  Column {
    id: col
    anchors.fill: parent
    spacing: Style.space(8)

    // ---- Header: title and running summary ----
    Item {
      width: parent.width
      height: Math.max(glanceTitle.height, glanceSummary.height)

      Text {
        id: glanceTitle
        textFormat: Text.PlainText
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: strings.t("panel.title")
        color: card.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
      }

      Text {
        id: glanceSummary
        textFormat: Text.PlainText
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: strings.t("glance.summary")
          .arg(fmt(card.fleet ? card.fleet.totalRunning : 0, 0))
          .arg(fmt(card.fleet ? card.fleet.totalCount : 0, 0))
        color: card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }
    }

    // ---- Running instances, busiest first ----
    Column {
      width: parent.width
      spacing: Style.space(3)
      visible: card.glanceRows.length > 0

      Repeater {
        model: card.glanceRows

        Row {
          id: glanceRow
          required property var modelData

          width: parent.width
          spacing: Style.space(6)

          Text {
            textFormat: Text.PlainText
            width: Style.space(14)
            horizontalAlignment: Text.AlignHCenter
            text: glanceRow.modelData.glyph
            color: card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width - Style.space(181)
            elide: Text.ElideRight
            text: glanceRow.modelData.name
            color: card.fg
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            textFormat: Text.PlainText
            width: Style.space(155)
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideRight
            text: card.rowStats(glanceRow.modelData)
            color: card.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            anchors.verticalCenter: parent.verticalCenter
          }
        }
      }
    }

    Text {
      textFormat: Text.PlainText
      visible: card.fleet && card.fleet.glanceOverflow > 0
      text: strings.t("glance.more").arg(fmt(card.fleet ? card.fleet.glanceOverflow : 0, 0))
      color: card.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      leftPadding: Style.space(20)
    }

    PanelSeparator {
      visible: card.statusLines.length > 0
      foreground: card.fg
    }

    // ---- Engine trouble ----
    Column {
      width: parent.width
      spacing: Style.space(2)
      visible: card.statusLines.length > 0

      Repeater {
        model: card.statusLines

        Text {
          id: statusLine
          required property var modelData
          textFormat: Text.PlainText
          width: parent.width
          elide: Text.ElideRight
          text: statusLine.modelData
          color: card.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          leftPadding: Style.space(20)
        }
      }
    }

    // ---- Nothing running ----
    Column {
      width: parent.width
      spacing: Style.space(2)
      visible: card.glanceRows.length === 0

      Text {
        textFormat: Text.PlainText
        text: strings.t("glance.noneRunning")
        color: card.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        leftPadding: Style.space(4)
      }

      Text {
        textFormat: Text.PlainText
        visible: card.stoppedCount > 0
        text: strings.tn("glance.stopped", card.stoppedCount).arg(fmt(card.stoppedCount, 0))
        color: card.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        leftPadding: Style.space(4)
      }
    }

    // ---- Host totals ----
    Text {
      textFormat: Text.PlainText
      visible: card.fleet && card.fleet.hostSampled
      text: card.fleet && card.fleet.hostSampled
        ? strings.t("panel.host")
          .arg(Model.formatPct(card.fleet.hostCpuPct, fmt))
          .arg(Model.formatBytes(card.fleet.hostMemUsed, fmt) + " / " + Model.formatBytes(card.fleet.hostMemTotal, fmt))
        : ""
      color: card.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
  }
}
