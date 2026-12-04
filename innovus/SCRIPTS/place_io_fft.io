(globals
	version = 3
	io_order = default
)

(iopad

	(topleft
		(inst  name="corner0"	place_status=placed )	# Corner no: 1 (top left)
  	  )

	(topright
		(inst  name="corner1"	place_status=placed )	# Corner no: 2 (top right)
  	  )

	(bottomleft
		(inst  name="corner2"	place_status=placed )	# Corner no: 3 (bottom left)
  	  )

	(bottomright
		(inst  name="corner3"	place_status=placed )	# Corner no: 4 (bottom right)
  	  )

    (left
    (inst name="clk_pad" place_status=fixed)
    (inst name="rst_pad" place_status=fixed)
    (inst name="vss0"    place_status=fixed)    
    )

    (top
    (inst name="vdd0"       place_status=fixed)
    (inst name="begin_input_pad" place_status=fixed)
    (inst name="begin_output_pad" place_status=fixed)
    )

    (right

    (inst name="data_out_pad" place_status=fixed)
    (inst name="output_ready_pad" place_status=fixed)
    )


    (bottom
    (inst name="data_in_pad" place_status=fixed)
    (inst name="input_ready_pad" place_status=fixed)
    )


)
