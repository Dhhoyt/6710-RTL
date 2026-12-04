; Database operations used by tapeout.py.

procedure(fftTapeoutLibrary(name)
  let((lib)
    lib = ddGetObj(name)
    unless(lib
      lib = ddCreateLib(name)
    )
    unless(lib
      error("Could not create library %s\n" name)
    )
    unless(equal(techGetTechFile(lib)~>libName "tsmc18") || techBindTechFile(lib "tsmc18")
      error("Could not attach the technology for library %s\n" name)
    )
    t
  )
)

procedure(fftTapeoutOpen(lib cell)
  let((cv)
    cv = dbOpenCellViewByType(lib cell "layout" "maskLayout" "r")
    unless(cv
      error("Missing layout %s/%s\n" lib cell)
    )
    cv
  )
)

procedure(fftTapeoutPrepareImport(lib cell)
  fftTapeoutLibrary(lib)
  when(ddGetObj(lib cell "layout")
    error("Layout %s/%s already exists. Use a new work directory for a fresh import.\n" lib cell)
  )
  t
)

procedure(fftTapeoutNew(lib cell)
  let((cv)
    when(ddGetObj(lib cell "layout")
      error("Layout %s/%s already exists. Use a new cell name.\n" lib cell)
    )
    cv = dbOpenCellViewByType(lib cell "layout" "maskLayout" "w")
    unless(cv
      error("Could not create layout %s/%s\n" lib cell)
    )
    cv
  )
)

procedure(fftTapeoutInstance(cv master name xy)
  let((inst)
    inst = dbCreateInst(cv master name xy "R0")
    unless(inst
      error("Could not place instance %s\n" name)
    )
    inst
  )
)

procedure(fftTapeoutSave(cv)
  unless(dbSave(cv)
    error("Could not save %s/%s\n" cv~>libName cv~>cellName)
  )
  dbClose(cv)
  t
)

procedure(fftTapeoutPowerPinLocation(cv padCell name)
  let((pads pad master labels)
    pads = setof(inst cv~>instances
      equal(inst~>libName "PADS_LIB") && equal(inst~>cellName padCell))
    unless(length(pads) == 1
      error("Expected one %s instance for %s; found %d\n" padCell name length(pads))
    )
    pad = car(pads)
    master = fftTapeoutOpen("PADS_LIB" padCell)
    ; Use the library's bond-pad label and apply the placed pad's orientation.
    labels = setof(shape master~>shapes
      equal(shape~>objType "label") && equal(shape~>lpp '("METAL6" "pin")) &&
      equal(shape~>theLabel name))
    unless(length(labels) == 1
      error("Expected one METAL6 pin label named %s in PADS_LIB/%s\n" name padCell)
    )
    dbTransformPoint(car(labels)~>xy pad~>transform)
  )
)

procedure(fftTapeoutAddPowerPins(lib cell)
  let((cv locations lpp name xy net term box rect)
    cv = dbOpenCellViewByType(lib cell "layout" "maskLayout" "a")
    unless(cv && equal(cv~>mode "a")
      error("Unable to edit %s/%s/layout. Check that it exists and is unlocked.\n" lib cell)
    )
    locations = list(list("VDD" fftTapeoutPowerPinLocation(cv "pad_vdd" "VDD"))
                     list("VSS" fftTapeoutPowerPinLocation(cv "pad_gnd" "VSS")))
    lpp = '("METAL6" "pin")
    foreach(entry locations
      name = car(entry)
      xy = cadr(entry)
      unless(dbFindTermByName(cv name)
        net = dbMakeNet(cv name)
        term = dbCreateTerm(net name "inputOutput")
        box = list(list(xCoord(xy)-1 yCoord(xy)-1) list(xCoord(xy)+1 yCoord(xy)+1))
        rect = dbCreateRect(cv lpp box)
        unless(dbCreatePin(net rect name term) &&
               dbCreateLabel(cv lpp xy name "centerCenter" "R0" "stick" 1.0)
          error("Could not create pin and label for %s in %s/%s\n" name lib cell)
        )
        printf("Added %s on METAL6 pin at %L\n" name xy)
      )
    )
    fftTapeoutSave(cv)
  )
)

procedure(fftTapeoutCopyPortLabels(cv inst)
  ; The course LVS deck reads port text at the primary cell only.
  foreach(shape inst~>master~>shapes
    when(equal(shape~>objType "label") && equal(shape~>lpp '("METAL6" "pin"))
      unless(dbCopyFig(shape cv inst~>transform)
        error("Could not copy port label %s into %s\n" shape~>theLabel cv~>cellName)
      )
    )
  )
)

procedure(fftTapeoutConnectSeal(cv chip)
  let((core ground xy padEdge y slotX)
    core = chip~>master
    ground = car(setof(inst core~>instances
      equal(inst~>libName "PADS_LIB") && equal(inst~>cellName "pad_gnd")))
    xy = dbTransformPoint(fftTapeoutPowerPinLocation(core "pad_gnd" "VSS") chip~>transform)
    unless(equal(ground~>orient "R270") && zerop(xCoord(ground~>xy))
      error("Expected the FFT ground pad on the left edge\n")
    )
    padEdge = xCoord(dbTransformPoint(ground~>xy chip~>transform))
    y = yCoord(xy)
    ; The left ring spans x = -10.9 to -5 um. The 38 um bridge satisfies
    ; the dummy metal aspect rule and needs slots under the wide-metal rule.
    unless(dbCreateRect(cv '("METAL6" "dummy") list(list(-7.5 y-19) list(padEdge+1 y+19)))
      error("Could not connect VSS to the sealring\n")
    )
    slotX = 8
    while(slotX+12 < padEdge-8
      unless(dbCreateRect(cv '("METAL6" "slot") list(list(slotX y-4) list(slotX+12 y+4)))
        error("Could not slot the VSS bridge\n")
      )
      slotX = slotX+20
    )
    fftTapeoutCopyPortLabels(cv chip)
  )
)

procedure(fftTapeoutSeal(lib coreCell sealedCell)
  let((core ring cv coreBox ringBox dx dy grid chip)
    core = fftTapeoutOpen(lib coreCell)
    ring = fftTapeoutOpen("sealring" "tsmc_c018_sealring_1p6m")
    coreBox = core~>bBox
    ringBox = ring~>bBox
    when(xCoord(upperRight(coreBox)) - xCoord(lowerLeft(coreBox)) > 2000 ||
         yCoord(upperRight(coreBox)) - yCoord(lowerLeft(coreBox)) > 2000
      error("FFT layout including pads exceeds 2000 um on at least one side.\n")
    )
    grid = techGetMfgGridResolution(techGetTechFile(core))
    unless(grid && grid > 0
      error("Manufacturing grid unavailable for %s\n" lib)
    )
    dx = xCoord(centerBox(ringBox)) - xCoord(centerBox(coreBox))
    dy = yCoord(centerBox(ringBox)) - yCoord(centerBox(coreBox))
    cv = fftTapeoutNew(lib sealedCell)
    fftTapeoutInstance(cv ring "sealring" 0:0)
    chip = fftTapeoutInstance(cv core "fft_chip" list(round(dx/grid)*grid round(dy/grid)*grid))
    fftTapeoutConnectSeal(cv chip)
    fftTapeoutSave(cv)
  )
)

procedure(fftTapeoutRemoveFillTiles(lib cell boxes)
  let((cv)
    cv = dbOpenCellViewByType(lib cell "layout" "maskLayout" "a")
    unless(cv && equal(cv~>mode "a")
      error("Unable to edit the generated metal fill %s/%s\n" lib cell)
    )
    foreach(box boxes
      foreach(tile dbGetOverlaps(cv box '("METAL6" "dummy") 0)
        when(equal(tile~>objType "rect") && equal(tile~>bBox box)
          dbDeleteObject(tile)
          printf("Removed isolated METAL6 dummy tile %L in %s\n" box cell)
        )
      )
    )
    fftTapeoutSave(cv)
  )
)

procedure(fftTapeoutTrimMetalFill(lib cell)
  ; Four 3 x 3 um fill tiles flagged by full-chip Calibre UTM40K.A.2.
  ; Coordinates are local to the generated fill cells for this FFT floorplan.
  fftTapeoutRemoveFillTiles(lib cell '(((14.510 130.010) (17.510 133.010))
                                      ((130.010 14.510) (133.010 17.510))
                                      ((1779.015 67.215) (1782.015 70.215))))
  when(ddGetObj(lib "fft_top_metalfill" "layout")
    fftTapeoutRemoveFillTiles(lib "fft_top_metalfill" '(((1243.540 235.135) (1246.540 238.135))))
  )
)

procedure(fftTapeoutMerge(lib sealedCell polyLib polyCell metalLib metalCell finalCell)
  let((sealed poly metal cv chip)
    fftTapeoutTrimMetalFill(metalLib metalCell)
    sealed = fftTapeoutOpen(lib sealedCell)
    poly = fftTapeoutOpen(polyLib polyCell)
    metal = fftTapeoutOpen(metalLib metalCell)
    cv = fftTapeoutNew(lib finalCell)
    ; Both fill decks were run on the sealed cell with its original origin.
    chip = fftTapeoutInstance(cv sealed "sealed_chip" 0:0)
    fftTapeoutCopyPortLabels(cv chip)
    fftTapeoutInstance(cv poly "polyfill" 0:0)
    fftTapeoutInstance(cv metal "metalfill" 0:0)
    fftTapeoutSave(cv)
  )
)
